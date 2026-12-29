package tty

import "core:fmt"
import "core:os"
import "core:strings"
import cterm "core:terminal"
import "core:time"
import "src:app/cli"
import scenes "src:app/scene"
import cameras "src:camera"
import "src:framebuffer"
import "src:logs"
import "src:resolution"
import "src:term/caps"
import "src:term/cells"
import "src:term/escape"
import "src:term/input"
import "src:tiled"

// Asks the loop to stop, from a signal handler: `user_data` is its running flag.
@(private = "file")
stop_on_signal :: proc "contextless" (user_data: rawptr) -> bool {
	(^bool)(user_data)^ = false
	return true
}

// Interactive terminal pres: renders the scene to stdout as ANSI
// quadrant-block cells. The render resolution tracks the terminal size and
// true cell aspect, so the image fills the window and refits on resize.
// Keys mirror SDL bindings (WASD/arrows move, E/Q vertical); the mouse
// wheel dollies; ESC or Ctrl-C quits. `--frames N` bounds the loop.
run :: proc(options: cli.Options, mode: cli.Terminal_Mode, renderer: ^tiled.Renderer) -> bool {
	loaded := new(scenes.Assets)
	defer free(loaded)
	defer scenes.destroy(loaded)
	if err := scenes.load(
		options.gltf_path,
		options.variant_arg,
		!options.hard_shadows,
		loaded,
		renderer,
	); err != nil {
		return false
	}

	fb, fb_err := framebuffer.init_ex(cli.WIDTH, cli.HEIGHT, true)
	if fb_err != .None {
		logs.error(.App, "no framebuffer of %dx%d: %v", cli.WIDTH, cli.HEIGHT, fb_err)
		return false
	}

	defer framebuffer.destroy(&fb)
	builtin: Maybe(scenes.Builtin)
	if options.gltf_path == "" {
		builtin = scenes.Builtin {
			mesh = &loaded.mesh,
			tex  = &loaded.tex,
		}
	}

	scene := scenes.scene_of(loaded, renderer, !options.hard_shadows, builtin)
	camera := scenes.camera_for_aspect(&scene, f32(cli.WIDTH) / f32(cli.HEIGHT))
	return loop(&fb, &scene, camera, options, mode)
}

@(private = "file")
loop :: proc(
	fb: ^framebuffer.Framebuffer,
	scene: ^scenes.Scene,
	initial_camera: cameras.Camera,
	options: cli.Options,
	mode: cli.Terminal_Mode,
) -> bool {
	input_state := Input_State {
		camera  = initial_camera,
		glyphs  = mode.glyphs,
		dirty   = true,
		running = true,
	}

	// Declared first so that leaving raw mode runs after the output is torn down.
	output: Output
	raw_mode := raw_enter()
	if raw_mode.active {
		// A signal outside the terminal (kill, a closed shell) stops the loop
		// the same way, so raw mode and the alternate screen are left behind.
		cterm.set_termination_handler(stop_on_signal, &input_state.running)
	}
	defer if raw_mode.active {
		cterm.set_termination_handler(nil, nil)
	}

	// Deferred before the leave so that it runs after it: the alternate screen
	// would take the messages with it.
	failure: scenes.Failure
	summary: Summary
	defer report_run(failure, summary, mode.supersample)

	// Not even a message may be printed over the picture.
	logs.hold_console()
	defer logs.release_console()
	held_keys := false
	protocol: caps.Protocol
	defer raw_leave(&raw_mode, &protocol, &held_keys)

	term := caps.detect(mode.protocol, cli.os_env)
	protocol = term.protocol
	proto_forced, sync_output, wrap_tmux := term.forced, term.sync_output, term.tmux
	fps := mode.fps
	frame_interval := time.Second / time.Duration(fps) if fps > 0 else 0
	write_all_string(escape.ENTER)
	if raw_mode.active {
		write_all_string(escape.ENTER_MOUSE)
	}
	if protocol == .Unicode && !proto_forced && raw_mode.active {
		if kitty_query_supported() {
			protocol = .Kitty
		}
	}

	use_shm :=
		protocol == .Kitty &&
		!wrap_tmux &&
		raw_mode.active &&
		cterm.is_terminal(os.stdin) &&
		kitty_shm_supported()

	output_init(&output, protocol, use_shm)
	defer output_destroy(&output)
	output.sync_output, output.wrap_tmux = sync_output, wrap_tmux
	// Last, as the probes above would swallow the answer. Not through tmux,
	// which does not pass the protocol on.
	if protocol == .Kitty && raw_mode.active && !wrap_tmux {
		write_all_string(input.ENABLE_HELD_KEYS)
		held_keys = true
	}

	// A sixel image is drawn pixel for pixel, so a smaller frame would shrink it.
	fixed_size := options.fixed_size
	scaler := resolution.init(fps, !fixed_size && protocol != .Sixel)
	// Images are shown pixel for pixel, where a large drop in size is plain to
	// see: never below 70 percent of each side. Only through shared memory: an
	// image sent as PNG needs every size it can drop.
	if use_shm {
		scaler.coarsest = resolution.SHARP_LEVEL
	}
	logs.info(
		.Terminal,
		"protocol %v (forced %v), shared memory %v, synchronized output %v, tmux %v, raw input %v",
		protocol,
		proto_forced,
		use_shm,
		sync_output,
		wrap_tmux,
		raw_mode.active,
	)

	drawn_size: [2]int
	lowest: [2]int
	samples_fb: framebuffer.Framebuffer
	defer framebuffer.destroy(&samples_fb)

	drawn_supersampled := false
	supersampled_frames := 0
	parser: input.Parser
	keys := make([dynamic]input.Key, 0, 32)
	defer delete(keys)

	grid: Cell_Grid // no terminal matches the empty one
	presented := 0
	loop_start := time.tick_now()
	polled_at := loop_start
	rendered_at := loop_start
	moved_at := loop_start
	for input_state.running {
		// Nothing in temp storage survives an iteration.
		defer free_all(context.temp_allocator)
		if options.frame_limit > 0 && presented >= options.frame_limit {
			break
		}

		logs.set_frame(presented + 1)
		frame_start := time.tick_now()
		poll_dt := f32(min(time.duration_seconds(time.tick_lap_time(&polled_at)), 0.1))
		if poll_input(&input_state, scene, &output.pres, &parser, &keys, poll_dt) {
			break
		}

		new_grid := query_cell_grid()
		grid_changed := new_grid.cols != grid.cols || new_grid.rows != grid.rows
		if new_grid != grid {
			grid = new_grid
			width, height := render_size(protocol, grid)
			if width != fb.width || height != fb.height {
				if resize_err := framebuffer.set_size(fb, width, height); resize_err != .None {
					failure = {.Resize, resize_err}
					break
				}
			}
			if !input_state.camera_touched && scene.authored == nil {
				input_state.camera = scenes.camera_for_aspect(
					scene,
					f32(fb.width) / f32(fb.height),
				)
			}
			logs.debug(
				.Terminal,
				"terminal is %dx%d cells, drawing %dx%d pixels",
				grid.cols,
				grid.rows,
				fb.width,
				fb.height,
			)

			input_state.dirty = true
			clear(&scaler.samples)
			if grid_changed {
				cells.reset(&output.pres)
				write_all_string("\x1b[2J")
			}
		}

		still :=
			!input_state.dirty &&
			scene.anim_count == 0 &&
			time.tick_since(moved_at) >= resolution.STILL_DELAY
		// Cells average several pixels each, which already smooths edges.
		sharpen :=
			mode.supersample &&
			protocol != .Unicode &&
			fb.width * fb.height <= framebuffer.SUPERSAMPLE_MAX_PIXELS

		refine := still && (drawn_size != {fb.width, fb.height} || sharpen && !drawn_supersampled)
		idle := !input_state.dirty && scene.anim_count == 0 && options.frame_limit == 0
		if idle && !refine {
			// Poll floor keeps an uncapped idle loop from spinning.
			idle_interval := max(frame_interval, 4 * time.Millisecond)
			elapsed := time.tick_since(frame_start)
			if elapsed < idle_interval {
				time.sleep(idle_interval - elapsed)
			}
			continue
		}

		now := time.tick_now()
		frame_dt := time.duration_seconds(time.tick_diff(rendered_at, now))
		rendered_at = now
		scene.anim_time += f32(min(frame_dt, scenes.MAX_FRAME_DT))
		if input_state.dirty {
			moved_at = now
		}

		width, height := resolution.extent(&scaler, fb.width, fb.height, still)
		frame := framebuffer.view(fb, width, height)
		drawn_size = {width, height}
		if presented == 0 || width * height < lowest.x * lowest.y {
			lowest = drawn_size
		}

		drawn_supersampled = sharpen && still
		antialias := !options.no_antialias && protocol != .Unicode
		camera := input_state.camera
		failure = scenes.draw(scene, &frame, &samples_fb, camera, drawn_supersampled, antialias)
		if failure.step != .None {
			break
		}
		if drawn_supersampled {
			supersampled_frames += 1
		}

		strings.builder_reset(&output.builder)
		if output.sync_output {
			strings.write_string(&output.builder, escape.SYNC_BEGIN)
		}

		wrap_start := strings.builder_len(output.builder)
		encode_frame(
			&output,
			&frame,
			grid,
			input_state.glyphs,
			&scene.renderer.state.executor,
			fb.width,
			fb.height,
		)
		// Writing is left out of the cost: a slow terminal is not a slow frame.
		if !still {
			cost_ms := time.duration_milliseconds(time.tick_since(now))
			resolution.record(&scaler, cost_ms)
		}
		if output.wrap_tmux {
			escape.tmux_wrap(&output.builder, wrap_start)
		}
		if output.sync_output {
			strings.write_string(&output.builder, escape.SYNC_END)
		}
		if strings.builder_len(output.builder) > 0 {
			write_all_string(strings.to_string(output.builder))
		}
		logs.trace(
			.Terminal,
			"%dx%d drawn and encoded in %.2f ms, %d KB",
			width,
			height,
			time.duration_milliseconds(time.tick_since(now)),
			strings.builder_len(output.builder) / 1024,
		)

		presented += 1
		input_state.dirty = false
		elapsed := time.tick_since(frame_start)
		if elapsed < frame_interval {
			time.sleep(frame_interval - elapsed)
		}
	}
	summary = {
		presented    = presented,
		supersampled = supersampled_frames,
		seconds      = time.duration_seconds(time.tick_since(loop_start)),
		lowest       = lowest,
	}
	return failure.step == .None
}

// What a terminal run did, kept until it can be printed.
@(private = "file")
Summary :: struct {
	presented, supersampled: int,
	seconds:                 f64,
	lowest:                  [2]int, // smallest render size
}

@(private = "file")
report_run :: proc(failure: scenes.Failure, summary: Summary, supersample: bool) {
	scenes.report(failure)
	fps := f64(summary.presented) / max(summary.seconds, 1e-9)
	logs.info(
		.Terminal,
		"%d frames in %.1f s (%.1f fps), %d supersampled, smallest %dx%d",
		summary.presented,
		summary.seconds,
		fps,
		summary.supersampled,
		summary.lowest.x,
		summary.lowest.y,
	)
	fmt.eprintfln(
		"raster-odin: presented %d frames (%.1f fps), lowest render size %dx%d",
		summary.presented,
		fps,
		summary.lowest.x,
		summary.lowest.y,
	)
	if supersample {
		fmt.eprintfln("raster-odin: %d frames supersampled", summary.supersampled)
	}
}
