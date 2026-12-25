package main

import "core:fmt"
import "core:os"
import "core:strings"
import cterm "core:terminal"
import "core:time"
import "src:memory"
import "src:presenter"
import "src:render"
import cam "src:render/camera"

// Camera for the current render aspect: the whole model is framed and
// centered with margin for any mesh (including the OBJ "clipping sphere",
// whose curated SDL pose deliberately crosses the viewport edge).
camera_for_aspect :: proc(scene: ^App_Scene, aspect: f32) -> cam.FREE_LOOK_CAMERA {
	if scene.use_gltf {
		return render.gltf_scene_framed_camera(scene.submeshes, aspect)
	}
	return render.mesh_framed_camera(scene.mesh, aspect)
}

run_terminal :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: cam.FREE_LOOK_CAMERA,
	options: Cli_Options,
) -> bool {
	input_state := Terminal_Input_State {
		camera  = initial_camera,
		glyphs  = options.glyphs,
		dirty   = true,
		running = true,
	}

	// Declared first so that leaving raw mode runs after the output is torn down.
	output: Terminal_Output
	raw_mode := terminal_raw_enter()
	// Deferred before the leave so that it runs after it: the alternate screen
	// would take the messages with it.
	failure: View_Failure
	summary: Terminal_Summary
	defer report_terminal_run(failure, summary, options.supersample)
	defer terminal_raw_leave(&raw_mode, output.protocol)

	protocol, proto_forced, sync_output, wrap_tmux := select_term_protocol(options.term_protocol)
	fps := options.fps
	frame_interval := time.Second / time.Duration(fps) if fps > 0 else 0
	write_all_string(TERMINAL_ENTER)
	if raw_mode.active {
		write_all_string(TERMINAL_ENTER_MOUSE)
	}
	if protocol == .Unicode && !proto_forced && cterm.is_terminal(os.stdin) {
		if kitty_query_supported() {
			protocol = .Kitty
		}
	}

	terminal_output_init(&output)
	defer terminal_output_destroy(&output)

	output.protocol, output.sync_output, output.wrap_tmux = protocol, sync_output, wrap_tmux
	output.use_shm =
		protocol == .Kitty &&
		!wrap_tmux &&
		raw_mode.active &&
		cterm.is_terminal(os.stdin) &&
		kitty_shm_supported()

	// A sixel image is drawn pixel for pixel, so a smaller frame would shrink it.
	fixed_size := options.fixed_size
	scaler := render.resolution_scaler_init(fps, !fixed_size && protocol != .Sixel)
	drawn_size: [2]int
	lowest: [2]int
	samples_fb: memory.Framebuffer
	defer memory.framebuffer_destroy(&samples_fb)

	drawn_supersampled := false
	supersampled_frames := 0
	parser: presenter.Input_Parser
	keys := make([dynamic]presenter.Key, 0, 32)
	defer delete(keys)

	grid := Cell_Grid{-1, -1, -1}
	presented := 0
	loop_start := time.tick_now()
	rendered_at := loop_start
	moved_at := loop_start
	for input_state.running {
		// Nothing in temp storage survives an iteration.
		defer free_all(context.temp_allocator)
		if options.frame_limit > 0 && presented >= options.frame_limit {
			break
		}

		frame_start := time.now()
		if terminal_poll_input(&input_state, scene, &output.pres, &parser, &keys) {
			break
		}

		new_grid := query_cell_grid()
		grid_changed := new_grid.cols != grid.cols || new_grid.rows != grid.rows
		if grid_changed || new_grid.aspect != grid.aspect {
			grid = new_grid
			width, height := presenter.presenter_render_size(grid.cols, grid.rows, grid.aspect)
			if width != fb.width || height != fb.height {
				if resize_err := memory.framebuffer_resize(fb, width, height);
				   resize_err != .None {
					failure = {"framebuffer resize failed", resize_err}
					break
				}
			}
			if !input_state.camera_touched {
				input_state.camera = camera_for_aspect(scene, f32(fb.width) / f32(fb.height))
			}

			input_state.dirty = true
			scaler.sample_count = 0
			if grid_changed {
				presenter.presenter_reset(&output.pres)
				write_all_string("\x1b[2J")
			}
		}

		still :=
			!input_state.dirty &&
			scene.anim_count == 0 &&
			time.tick_since(moved_at) >= render.RESOLUTION_STILL_DELAY
		// Cells average several pixels each, which already smooths edges.
		sharpen :=
			options.supersample &&
			protocol != .Unicode &&
			fb.width * fb.height <= memory.SUPERSAMPLE_MAX_PIXELS

		refine := still && (drawn_size != {fb.width, fb.height} || sharpen && !drawn_supersampled)
		idle := !input_state.dirty && scene.anim_count == 0 && options.frame_limit == 0
		if idle && !refine {
			// Poll floor keeps an uncapped idle loop from spinning.
			idle_interval := max(frame_interval, 4 * time.Millisecond)
			elapsed := time.since(frame_start)
			if elapsed < idle_interval {
				time.sleep(idle_interval - elapsed)
			}
			continue
		}

		now := time.tick_now()
		frame_dt := time.duration_seconds(time.tick_diff(rendered_at, now))
		rendered_at = now
		scene.anim_time += f32(min(frame_dt, MAX_FRAME_DT))
		if input_state.dirty {
			moved_at = now
		}

		width, height := render.resolution_scaler_extent(&scaler, fb.width, fb.height, still)
		frame := memory.framebuffer_view(fb, width, height)
		drawn_size = {width, height}
		if presented == 0 || width * height < lowest.x * lowest.y {
			lowest = drawn_size
		}

		drawn_supersampled = sharpen && still
		antialias := !options.no_antialias && output.protocol != .Unicode
		camera := input_state.camera
		failure = draw_view(scene, &frame, &samples_fb, camera, drawn_supersampled, antialias)
		if failure.what != "" {
			break
		}
		if drawn_supersampled {
			supersampled_frames += 1
		}

		strings.builder_reset(&output.builder)
		if output.sync_output {
			strings.write_string(&output.builder, "\x1b[?2026h")
		}

		wrap_start := strings.builder_len(output.builder)
		encode_terminal_frame(
			&output,
			&frame,
			grid,
			input_state.glyphs,
			&scene.tile_renderer.state.executor,
			fb.width,
			fb.height,
		)
		// Writing is left out of the cost: a slow terminal is not a slow frame.
		if !still {
			cost_ms := time.duration_milliseconds(time.tick_since(now))
			render.resolution_scaler_record(&scaler, cost_ms)
		}
		if output.wrap_tmux {
			presenter.tmux_wrap(&output.builder, wrap_start)
		}
		if output.sync_output {
			strings.write_string(&output.builder, "\x1b[?2026l")
		}
		if strings.builder_len(output.builder) > 0 {
			write_all_string(strings.to_string(output.builder))
		}

		presented += 1
		input_state.dirty = false
		elapsed := time.since(frame_start)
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
	return failure.what == ""
}

// What a terminal run did, kept until it can be printed.
@(private = "file")
Terminal_Summary :: struct {
	presented, supersampled: int,
	seconds:                 f64,
	lowest:                  [2]int, // smallest render size
}

@(private = "file")
report_terminal_run :: proc(failure: View_Failure, summary: Terminal_Summary, supersample: bool) {
	report_failure(failure)
	fmt.eprintfln(
		"raster-odin: presented %d frames (%.1f fps), lowest render size %dx%d",
		summary.presented,
		f64(summary.presented) / max(summary.seconds, 1e-9),
		summary.lowest.x,
		summary.lowest.y,
	)
	if supersample {
		fmt.eprintfln("raster-odin: %d frames supersampled", summary.supersampled)
	}
}
