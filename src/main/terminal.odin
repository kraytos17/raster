package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import posix "core:sys/posix"
import cterm "core:terminal"
import "core:time"
import "src:memory"
import "src:render"
import "src:terminal"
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
camera_for_aspect :: proc(scene: ^App_Scene, aspect: f32) -> render.FREE_LOOK_CAMERA {
	if scene.use_gltf {
		return gltf_scene_framed_camera(scene.submeshes, aspect)
	}
	return gltf_framed_camera(scene.mesh, aspect)
}

// Interactive terminal presenter: renders the scene to stdout as ANSI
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
			if idx := strings.index(text, "i=31"); idx >= 0 && strings.contains(text[idx:], "OK") {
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

run_terminal :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: render.FREE_LOOK_CAMERA,
	frame_limit: int,
	initial_glyphs: terminal.Glyph_Mode,
	protocol_override: string,
) {
	protocol: terminal.Term_Protocol = .Unicode
	proto_forced := false
	camera := initial_camera
	camera_touched := false
	glyphs := initial_glyphs
	// Raw, non-blocking-by-termios input. VMIN=0/VTIME=0 makes read()
	// return immediately when no bytes are pending, WITHOUT setting
	// O_NONBLOCK: stdin and stdout share one tty file description, so
	// O_NONBLOCK would make large frame writes fail with EAGAIN mid-frame
	// and tear the screen.
	saved: posix.termios
	raw_active := false
	stdin_fd := posix.FD(0)
	if cterm.is_terminal(os.stdin) {
		if posix.tcgetattr(stdin_fd, &saved) == .OK {
			raw := saved
			raw.c_lflag -= {.ECHO, .ICANON, .ISIG, .IEXTEN}
			raw.c_iflag -= {.ICRNL}
			raw.c_cc[.VMIN] = 0
			raw.c_cc[.VTIME] = 0
			if posix.tcsetattr(stdin_fd, .TCSANOW, &raw) == .OK {
				raw_active = true
			}
		}
	}
	defer {
		if raw_active {
			posix.tcsetattr(stdin_fd, .TCSANOW, &saved)
			write_all_string(TERMINAL_LEAVE_MOUSE)
		}
		if protocol == .Kitty {
			del_builder := strings.builder_make()
			terminal.kitty_delete_frame(&del_builder, 1)
			write_all_string(strings.to_string(del_builder))
			strings.builder_destroy(&del_builder)
		}
		write_all_string(TERMINAL_LEAVE)
	}

	protocol, proto_forced = terminal.term_protocol_from_env(env_lookup_adapter)
	if protocol_override != "" {
		if p2, f2 := terminal.term_protocol_from_override(protocol_override); f2 {
			protocol, proto_forced = p2, true
		}
	}

	sync_output := terminal.term_sync_supported(env_lookup_adapter)
	_, wrap_tmux := os.lookup_env_alloc("TMUX", context.temp_allocator)
	frame_interval := 33 * time.Millisecond
	if protocol != .Unicode {
		frame_interval = 50 * time.Millisecond
	}

	write_all_string(TERMINAL_ENTER)
	if raw_active {
		write_all_string(TERMINAL_ENTER_MOUSE)
	}
	if protocol == .Unicode && !proto_forced && cterm.is_terminal(os.stdin) {
		if kitty_query_supported() {
			protocol = .Kitty
			frame_interval = 50 * time.Millisecond
		}
	}

	image_sent := false
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	presenter := terminal.presenter_init()
	defer terminal.presenter_destroy(&presenter)

	parser: terminal.Input_Parser
	keys := make([dynamic]terminal.Key, 0, 32)
	defer delete(keys)

	dirty := true
	cols, rows := -1, -1
	cell_aspect: f32 = -1
	presented := 0
	running := true
	for running {
		if frame_limit > 0 && presented >= frame_limit {
			break
		}

		frame_start := time.now()
		input: [64]byte
		for {
			n, read_err := os.read(os.stdin, input[:])
			if read_err != nil || n == 0 {
				break
			}

			terminal.input_feed(&parser, input[:n], &keys)
			if n < len(input) {
				break
			}
		}

		terminal.input_tick(&parser, &keys)
		step := render.free_look_movement_speed(camera) * (1.0 / 30.0)
		forward := vmath.Vec3f{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
		right := vmath.Vec3f{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
		for key in keys {
			switch key {
			case .Quit:
				running = false
			case .Forward:
				camera.position += forward * step
			case .Back:
				camera.position -= forward * step
			case .Left:
				camera.position -= right * step
			case .Right:
				camera.position += right * step
			case .Rise:
				camera.position.y += step
			case .Fall:
				camera.position.y -= step
			case .Wheel_Forward:
				camera.position += forward * step * 2
			case .Wheel_Back:
				camera.position -= forward * step * 2
			case .Next_Animation:
				scene.anim_index = (scene.anim_index + 1) % max(1, scene.anim_count)
				scene.anim_time = 0
			case .Toggle_Glyphs:
				switch glyphs {
				case .Quadrant:
					glyphs = .Braille
				case .Braille:
					glyphs = .Half
				case .Half:
					glyphs = .Quadrant
				}
				terminal.presenter_reset(&presenter)
			}
			if key != .Quit {
				dirty = true
			}
			if key != .Quit && key != .Toggle_Glyphs && key != .Next_Animation {
				camera_touched = true
			}
		}

		clear(&keys)
		if !running {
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
			width, height := terminal.presenter_render_size(cols, rows, cell_aspect)
			if width != fb.width || height != fb.height {
				if resize_err := memory.framebuffer_resize(fb, width, height);
				   resize_err != .None {
					fmt.eprintln("raster-odin: framebuffer resize failed:", resize_err)
					break
				}
			}
			if !camera_touched {
				camera = camera_for_aspect(scene, f32(fb.width) / f32(fb.height))
			}

			dirty = true
			if grid_changed {
				terminal.presenter_reset(&presenter)
				write_all_string("\x1b[2J")
			}
		}
		if !dirty && frame_limit == 0 {
			elapsed := time.since(frame_start)
			if elapsed < frame_interval {
				time.sleep(frame_interval - elapsed)
			}
			continue
		}

		scene.anim_time += 1.0 / 30.0
		if !render_app_scene(scene, fb, camera) {
			fmt.eprintln("raster-odin: render failed")
			break
		}

		memory.present_tonemap(fb)
		strings.builder_reset(&builder)
		if sync_output {
			strings.write_string(&builder, "\x1b[?2026h")
		}

		wrap_start := strings.builder_len(builder)
		if protocol == .Unicode {
			terminal.encode_frame(&presenter, fb, cols, rows, cell_aspect, glyphs, &builder)
		} else {
			origin_c, origin_r, used_c, used_r := terminal.presenter_fit(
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
				png_bytes, png_ok := terminal.encode_fb_png(fb, fb.width, fb.height)
				if png_ok {
					if image_sent {
						terminal.kitty_delete_frame(&builder, 1)
					}

					terminal.kitty_encode_frame(
						&builder,
						png_bytes[:],
						1,
						fb.width,
						fb.height,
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
				png_bytes, png_ok := terminal.encode_fb_png(fb, fb.width, fb.height)
				if png_ok {
					terminal.iterm2_encode_frame(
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
				encoded_image = terminal.sixel_encode_frame(&builder, fb, fb.width, fb.height)
			case .Unicode:
			}
			if !encoded_image {
				terminal.encode_frame(&presenter, fb, cols, rows, cell_aspect, glyphs, &builder)
			}
		}
		if wrap_tmux {
			terminal.tmux_wrap(&builder, wrap_start)
		}
		if sync_output {
			strings.write_string(&builder, "\x1b[?2026l")
		}
		if strings.builder_len(builder) > 0 {
			write_all_string(strings.to_string(builder))
		}

		presented += 1
		dirty = false
		elapsed := time.since(frame_start)
		if elapsed < frame_interval {
			time.sleep(frame_interval - elapsed)
		}
	}
	fmt.eprintln("raster-odin: presented", presented, "frames")
}
