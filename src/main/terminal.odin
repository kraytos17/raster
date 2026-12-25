package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import posix "core:sys/posix"
import cterm "core:terminal"
import "core:time"
import "src:memory"
import "src:presenter"
import "src:render"
import cam "src:render/camera"
import "src:render/tiled"
import "src:vmath"

Terminal_Size :: struct {
	cols, rows:     int,
	xpixel, ypixel: int,
	ok:             bool,
}

TERMINAL_ENTER :: "\x1b[?1049h\x1b[?25l\x1b[2J"
TERMINAL_ENTER_MOUSE :: "\x1b[?1000h\x1b[?1006h"
TERMINAL_LEAVE_MOUSE :: "\x1b[?1006l\x1b[?1000l"
TERMINAL_LEAVE :: "\x1b[0m\x1b[?1049l\x1b[?25h"

write_all_stdout :: proc(input: []byte) {
	bytes := input
	for len(bytes) > 0 {
		n, write_err := os.write(os.stdout, bytes)
		if write_err != nil || n == 0 {
			break
		}
		bytes = bytes[n:]
	}
}

write_all_string :: proc(text: string) {
	write_all_stdout(transmute([]byte)text)
}

// Camera for the current render aspect: the whole model is framed and
// centered with margin for any mesh (including the OBJ "clipping sphere",
// whose curated SDL pose deliberately crosses the viewport edge).
camera_for_aspect :: proc(scene: ^App_Scene, aspect: f32) -> cam.FREE_LOOK_CAMERA {
	if scene.use_gltf {
		return render.gltf_scene_framed_camera(scene.submeshes, aspect)
	}
	return render.mesh_framed_camera(scene.mesh, aspect)
}

// Interactive terminal pres: renders the scene to stdout as ANSI
// quadrant-block cells. The render resolution tracks the terminal size and
// true cell aspect, so the image fills the window and refits on resize.
// Keys mirror SDL bindings (WASD/arrows move, E/Q vertical); the mouse
// wheel dollies; ESC or Ctrl-C quits. `--frames N` bounds the loop.
env_lookup_adapter :: proc(name: string) -> (string, bool) {
	return os.lookup_env_alloc(name, context.temp_allocator)
}

// Asks the terminal whether it supports the Kitty graphics protocol and
// waits up to 100 ms for the response (terminated by the DA1 reply).
// Response bytes are consumed here and never reach the input parser.
kitty_query_supported :: proc() -> bool {
	write_all_string("\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\\x1b[c")
	return kitty_reply_ok("i=31")
}

// Asks the terminal to load a one-pixel shared-memory image; only a terminal
// on this machine can.
kitty_shm_supported :: proc() -> bool {
	buffer: [64]u8
	name := presenter.kitty_shm_name(buffer[:], 0)
	if !presenter.kitty_shm_write(name, {0}) {
		return false
	}

	defer posix.shm_unlink(name)
	query := strings.builder_make(context.temp_allocator)
	if !presenter.kitty_shm_command(&query, "i=32,s=1,v=1,a=q,t=s,f=24", name) {
		return false
	}

	strings.write_string(&query, "\x1b[c")
	write_all_string(strings.to_string(query))
	return kitty_reply_ok("i=32")
}

// Reads the reply to a graphics query followed by a device-attributes request.
kitty_reply_ok :: proc(id: string) -> bool {
	acc: [2048]u8
	acc_len := 0
	start := time.now()
	for time.since(start) < 100 * time.Millisecond {
		tmp: [256]u8
		n, read_err := os.read(os.stdin, tmp[:])
		if read_err == nil && n > 0 {
			take := min(n, len(acc) - acc_len)
			copy(acc[acc_len:acc_len + take], tmp[:take])
			acc_len += take
			text := string(acc[:acc_len])
			if idx := strings.index(text, id); idx >= 0 && strings.contains(text[idx:], "OK") {
				return true
			}
			if acc_len >= 2 && acc[acc_len - 1] == 'c' {
				return false
			}
		} else {
			time.sleep(2 * time.Millisecond)
		}
	}
	return false
}

Terminal_Raw_Mode :: struct {
	saved:  posix.termios,
	active: bool,
	fd:     posix.FD,
}

// Raw, non-blocking-by-termios input. VMIN=0/VTIME=0 makes read()
// return immediately when no bytes are pending, WITHOUT setting
// O_NONBLOCK: stdin and stdout share one tty file description, so
// O_NONBLOCK would make large frame writes fail with EAGAIN mid-frame
// and tear the screen.
@(private)
terminal_raw_enter :: proc() -> Terminal_Raw_Mode {
	mode := Terminal_Raw_Mode {
		fd = posix.FD(0),
	}
	if cterm.is_terminal(os.stdin) {
		if posix.tcgetattr(mode.fd, &mode.saved) == .OK {
			raw := mode.saved
			raw.c_lflag -= {.ECHO, .ICANON, .ISIG, .IEXTEN}
			raw.c_iflag -= {.ICRNL}
			raw.c_cc[.VMIN] = 0
			raw.c_cc[.VTIME] = 0
			if posix.tcsetattr(mode.fd, .TCSANOW, &raw) == .OK {
				mode.active = true
			}
		}
	}
	return mode
}

@(private)
terminal_raw_leave :: proc(mode: ^Terminal_Raw_Mode, protocol: presenter.Term_Protocol) {
	if mode.active {
		posix.tcsetattr(mode.fd, .TCSANOW, &mode.saved)
		write_all_string(TERMINAL_LEAVE_MOUSE)
	}
	if protocol == .Kitty {
		del_builder := strings.builder_make()
		presenter.kitty_delete_frame(&del_builder, 1)
		write_all_string(strings.to_string(del_builder))
		strings.builder_destroy(&del_builder)
	}
	write_all_string(TERMINAL_LEAVE)
}

@(private)
select_term_protocol :: proc(
	protocol_override: string,
) -> (
	protocol: presenter.Term_Protocol,
	proto_forced: bool,
	sync_output: bool,
	wrap_tmux: bool,
) {
	protocol, proto_forced = presenter.term_protocol_from_env(env_lookup_adapter)
	if protocol_override != "" {
		if p2, f2 := presenter.term_protocol_from_override(protocol_override); f2 {
			protocol, proto_forced = p2, true
		}
	}

	sync_output = presenter.term_sync_supported(env_lookup_adapter)
	_, wrap_tmux = os.lookup_env_alloc("TMUX", context.temp_allocator)
	return protocol, proto_forced, sync_output, wrap_tmux
}

@(private)
Terminal_Input_State :: struct {
	camera:         cam.FREE_LOOK_CAMERA,
	camera_touched: bool,
	glyphs:         presenter.Glyph_Mode,
	dirty:          bool,
	running:        bool,
}

@(private)
terminal_poll_input :: proc(
	state: ^Terminal_Input_State,
	scene: ^App_Scene,
	pres: ^presenter.Presenter,
	parser: ^presenter.Input_Parser,
	keys: ^[dynamic]presenter.Key,
) -> bool {
	input: [64]byte
	for {
		n, read_err := os.read(os.stdin, input[:])
		if read_err != nil || n == 0 {
			break
		}

		presenter.input_feed(parser, input[:n], keys)
		if n < len(input) {
			break
		}
	}

	presenter.input_tick(parser, keys, time.tick_now())
	step := cam.free_look_movement_speed(state.camera) * (1.0 / 30.0)
	forward := vmath.Vec3{math.sin(state.camera.yaw), 0, -math.cos(state.camera.yaw)}
	right := vmath.Vec3{math.cos(state.camera.yaw), 0, math.sin(state.camera.yaw)}
	for key in keys {
		switch key {
		case .Quit:
			state.running = false
		case .Forward:
			state.camera.position += forward * step
		case .Back:
			state.camera.position -= forward * step
		case .Left:
			state.camera.position -= right * step
		case .Right:
			state.camera.position += right * step
		case .Rise:
			state.camera.position.y += step
		case .Fall:
			state.camera.position.y -= step
		case .Wheel_Forward:
			state.camera.position += forward * step * 2
		case .Wheel_Back:
			state.camera.position -= forward * step * 2
		case .Next_Animation:
			scene.anim_index = (scene.anim_index + 1) % max(1, scene.anim_count)
			scene.anim_time = 0
		case .Toggle_Glyphs:
			switch state.glyphs {
			case .Quadrant:
				state.glyphs = .Braille
			case .Braille:
				state.glyphs = .Half
			case .Half:
				state.glyphs = .Quadrant
			}
			presenter.presenter_reset(pres)
		}
		if key != .Quit {
			state.dirty = true
		}
		if key != .Quit && key != .Toggle_Glyphs && key != .Next_Animation {
			state.camera_touched = true
		}
	}

	clear(keys)
	return !state.running
}

run_terminal :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: cam.FREE_LOOK_CAMERA,
	frame_limit: int,
	fps: int,
	fixed_size: bool,
	antialias: bool,
	supersample: bool,
	initial_glyphs: presenter.Glyph_Mode,
	protocol_override: string,
) {
	protocol: presenter.Term_Protocol = .Unicode
	proto_forced := false
	input_state := Terminal_Input_State {
		camera  = initial_camera,
		glyphs  = initial_glyphs,
		dirty   = true,
		running = true,
	}

	raw_mode := terminal_raw_enter()
	defer terminal_raw_leave(&raw_mode, protocol)
	selected_protocol, selected_forced, sync_output, wrap_tmux := select_term_protocol(
		protocol_override,
	)

	frame_interval := time.Second / time.Duration(fps) if fps > 0 else 0
	protocol, proto_forced = selected_protocol, selected_forced
	write_all_string(TERMINAL_ENTER)
	if raw_mode.active {
		write_all_string(TERMINAL_ENTER_MOUSE)
	}
	if protocol == .Unicode && !proto_forced && cterm.is_terminal(os.stdin) {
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

	shm: presenter.Kitty_Shm
	defer presenter.kitty_shm_destroy(&shm)
	sixel := presenter.sixel_state_init()
	defer presenter.sixel_state_destroy(sixel)

	// A sixel image is drawn pixel for pixel, so a smaller frame would shrink it.
	scaler := render.resolution_scaler_init(fps, !fixed_size && protocol != .Sixel)
	drawn_size: [2]int
	lowest: [2]int
	samples_fb: memory.Framebuffer
	defer memory.framebuffer_destroy(&samples_fb)

	drawn_supersampled := false
	supersampled_frames := 0
	image_sent := false
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	pres := presenter.presenter_init()
	defer presenter.presenter_destroy(&pres)

	parser: presenter.Input_Parser
	keys := make([dynamic]presenter.Key, 0, 32)
	defer delete(keys)

	cols, rows := -1, -1
	cell_aspect: f32 = -1
	presented := 0
	loop_start := time.tick_now()
	rendered_at := loop_start
	moved_at := loop_start
	for input_state.running {
		// Nothing in temp storage survives an iteration.
		defer free_all(context.temp_allocator)
		if frame_limit > 0 && presented >= frame_limit {
			break
		}

		frame_start := time.now()
		if terminal_poll_input(&input_state, scene, &pres, &parser, &keys) {
			break
		}

		size := query_terminal_size()
		new_cols, new_rows := 80, 24
		new_aspect: f32 = 2
		if size.ok {
			new_cols, new_rows = size.cols, size.rows
			if size.xpixel > 0 && size.ypixel > 0 {
				measured :=
					(f32(size.ypixel) / f32(size.rows)) / (f32(size.xpixel) / f32(size.cols))
				new_aspect = clamp(measured, 1.2, 3.5)
			}
		}

		grid_changed := new_cols != cols || new_rows != rows
		if grid_changed || new_aspect != cell_aspect {
			cols, rows, cell_aspect = new_cols, new_rows, new_aspect
			width, height := presenter.presenter_render_size(cols, rows, cell_aspect)
			if width != fb.width || height != fb.height {
				if resize_err := memory.framebuffer_resize(fb, width, height);
				   resize_err != .None {
					fmt.eprintln("raster-odin: framebuffer resize failed:", resize_err)
					break
				}
			}
			if !input_state.camera_touched {
				input_state.camera = camera_for_aspect(scene, f32(fb.width) / f32(fb.height))
			}

			input_state.dirty = true
			scaler.sample_count = 0
			if grid_changed {
				presenter.presenter_reset(&pres)
				write_all_string("\x1b[2J")
			}
		}

		still :=
			!input_state.dirty &&
			scene.anim_count == 0 &&
			time.tick_since(moved_at) >= render.RESOLUTION_STILL_DELAY
		// Cells average several pixels each, which already smooths edges.
		sharpen :=
			supersample &&
			protocol != .Unicode &&
			fb.width * fb.height <= memory.SUPERSAMPLE_MAX_PIXELS

		refine := still && (drawn_size != {fb.width, fb.height} || sharpen && !drawn_supersampled)
		if !input_state.dirty && scene.anim_count == 0 && frame_limit == 0 && !refine {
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
		if drawn_supersampled {
			fit_err := memory.framebuffer_fit_samples(&samples_fb, width, height)
			if fit_err != .None {
				fmt.eprintln("raster-odin: supersampling failed:", fit_err)
				break
			}
		}

		target := &samples_fb if drawn_supersampled else &frame
		if !render_app_scene(scene, target, input_state.camera) {
			fmt.eprintln("raster-odin: render failed")
			break
		}
		if drawn_supersampled {
			tiled.present_supersampled_tiled(&samples_fb, frame.color, scene.tile_renderer)
			supersampled_frames += 1
		} else {
			tiled.present_tonemap_tiled(&frame, scene.tile_renderer)
		}
		if antialias && protocol != .Unicode && !drawn_supersampled {
			pixels, antialias_ok := tiled.antialias_tiled(&frame, scene.tile_renderer)
			if !antialias_ok {
				fmt.eprintln("raster-odin: anti-aliasing failed: out of memory")
				break
			}
			frame.color = pixels
		}

		strings.builder_reset(&builder)
		if sync_output {
			strings.write_string(&builder, "\x1b[?2026h")
		}

		wrap_start := strings.builder_len(builder)
		if protocol == .Unicode {
			presenter.encode_frame(
				&pres,
				&frame,
				cols,
				rows,
				cell_aspect,
				input_state.glyphs,
				&builder,
				&scene.tile_renderer.state.executor,
				fb.width,
				fb.height,
			)
		} else {
			origin_c, origin_r, used_c, used_r := presenter.presenter_fit(
				fb.width,
				fb.height,
				cols,
				rows,
				cell_aspect,
				1,
				1,
			)

			encoded_image := false
			switch protocol {
			case .Kitty:
				if use_shm {
					if image_sent {
						presenter.kitty_delete_frame(&builder, 1)
					}
					encoded_image = presenter.kitty_shm_encode_frame(
						&builder,
						&shm,
						frame.color,
						frame.width,
						frame.height,
						used_c,
						used_r,
						origin_c,
						origin_r,
					)

					image_sent |= encoded_image
					use_shm = encoded_image
				}
				if encoded_image {
					break
				}

				png_bytes, png_ok := presenter.encode_fb_png(&frame, frame.width, frame.height)
				if png_ok {
					if image_sent {
						presenter.kitty_delete_frame(&builder, 1)
					}

					presenter.kitty_encode_frame(
						&builder,
						png_bytes[:],
						1,
						frame.width,
						frame.height,
						used_c,
						used_r,
						origin_c,
						origin_r,
					)

					delete(png_bytes)
					image_sent = true
					encoded_image = true
				}
			case .ITerm2:
				png_bytes, png_ok := presenter.encode_fb_png(&frame, frame.width, frame.height)
				if png_ok {
					presenter.iterm2_encode_frame(
						&builder,
						png_bytes[:],
						used_c,
						used_r,
						origin_c,
						origin_r,
					)

					delete(png_bytes)
					encoded_image = true
				}
			case .Sixel:
				fmt.sbprintf(&builder, "\x1b[%d;%dH", origin_r + 1, origin_c + 1)
				encoded_image = presenter.sixel_encode_frame(
					&builder,
					&frame,
					frame.width,
					frame.height,
					sixel,
					&scene.tile_renderer.state.executor,
				)
			case .Unicode:
			}
			if !encoded_image {
				presenter.encode_frame(
					&pres,
					&frame,
					cols,
					rows,
					cell_aspect,
					input_state.glyphs,
					&builder,
					&scene.tile_renderer.state.executor,
					fb.width,
					fb.height,
				)
			}
		}
		// Writing is left out of the cost: a slow terminal is not a slow frame.
		if !still {
			cost_ms := time.duration_milliseconds(time.tick_since(now))
			render.resolution_scaler_record(&scaler, cost_ms)
		}
		if wrap_tmux {
			presenter.tmux_wrap(&builder, wrap_start)
		}
		if sync_output {
			strings.write_string(&builder, "\x1b[?2026l")
		}
		if strings.builder_len(builder) > 0 {
			write_all_string(strings.to_string(builder))
		}

		presented += 1
		input_state.dirty = false
		elapsed := time.since(frame_start)
		if elapsed < frame_interval {
			time.sleep(frame_interval - elapsed)
		}
	}

	seconds := time.duration_seconds(time.tick_since(loop_start))
	fmt.eprintfln(
		"raster-odin: presented %d frames (%.1f fps), lowest render size %dx%d",
		presented,
		f64(presented) / max(seconds, 1e-9),
		lowest.x,
		lowest.y,
	)
	if supersample {
		fmt.eprintfln("raster-odin: %d frames supersampled", supersampled_frames)
	}
}
