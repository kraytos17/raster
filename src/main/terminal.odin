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
	return gltf_framed_camera(scene.mesh, aspect)
}

// Interactive terminal presenter: renders the scene to stdout as ANSI
// quadrant-block cells. The render resolution tracks the terminal size and
// true cell aspect, so the image fills the window and refits on resize.
// Keys mirror SDL bindings (WASD/arrows move, E/Q vertical); the mouse
// wheel dollies; ESC or Ctrl-C quits. `--frames N` bounds the loop.
run_terminal :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: render.FREE_LOOK_CAMERA,
	frame_limit: int,
	initial_glyphs: terminal.Glyph_Mode,
) {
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
		write_all_string(TERMINAL_LEAVE)
	}

	write_all_string(TERMINAL_ENTER)
	if raw_active {
		write_all_string(TERMINAL_ENTER_MOUSE)
	}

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
		step := render.free_look_movement_speed(camera.position) * (1.0 / 30.0)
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
				camera.position.y += VERTICAL_SPEED * (1.0 / 30.0)
			case .Fall:
				camera.position.y -= VERTICAL_SPEED * (1.0 / 30.0)
			case .Wheel_Forward:
				camera.position += forward * step * 2
			case .Wheel_Back:
				camera.position -= forward * step * 2
			case .Toggle_Glyphs:
				glyphs = .Half if glyphs == .Quadrant else .Quadrant
				terminal.presenter_reset(&presenter)
			}
			if key != .Quit {
				dirty = true
			}
			if key != .Quit && key != .Toggle_Glyphs {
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
			if elapsed < 33 * time.Millisecond {
				time.sleep(33 * time.Millisecond - elapsed)
			}
			continue
		}
		if !render_app_scene(scene, fb, camera) {
			fmt.eprintln("raster-odin: render failed")
			break
		}

		memory.present_tonemap(fb)
		strings.builder_reset(&builder)
		terminal.encode_frame(&presenter, fb, cols, rows, cell_aspect, glyphs, &builder)
		if strings.builder_len(builder) > 0 {
			write_all_string(strings.to_string(builder))
		}

		presented += 1
		dirty = false
		elapsed := time.since(frame_start)
		if elapsed < 33 * time.Millisecond {
			time.sleep(33 * time.Millisecond - elapsed)
		}
	}
	fmt.eprintln("raster-odin: presented", presented, "frames")
}
