package main

import "core:c"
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

// Interactive terminal presenter: renders the same diffuse scene as the SDL
// path to stdout as ANSI half-block cells. Keys mirror SDL bindings
// (WASD/arrows move, E/Q vertical); ESC or Ctrl-C quits. `--frames N`
// bounds the loop exactly like SDL mode.
run_terminal :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: render.FREE_LOOK_CAMERA,
	frame_limit: int,
) {
	camera := initial_camera
	saved: posix.termios
	old_flags: c.int = 0
	raw_active := false
	stdin_fd := posix.FD(0)
	if cterm.is_terminal(os.stdin) {
		if posix.tcgetattr(stdin_fd, &saved) == .OK {
			raw := saved
			raw.c_lflag -= {.ECHO, .ICANON, .ISIG, .IEXTEN}
			raw.c_iflag -= {.ICRNL}
			if posix.tcsetattr(stdin_fd, .TCSANOW, &raw) == .OK {
				flags := posix.fcntl(stdin_fd, .GETFL)
				if flags >= 0 {
					old_flags = flags
					if posix.fcntl(stdin_fd, .SETFL, old_flags | c.int(posix.O_NONBLOCK)) >= 0 {
						raw_active = true
					}
				}
			}
		}
	}
	defer {
		if raw_active {
			posix.tcsetattr(stdin_fd, .TCSANOW, &saved)
			posix.fcntl(stdin_fd, .SETFL, old_flags)
		}
		os.write_string(os.stdout, "\x1b[0m\r\n\x1b[?25h")
	}

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	presenter := terminal.presenter_init()
	defer terminal.presenter_destroy(&presenter)
	dirty := true

	cols, rows := 80, 24
	if w, h, ok := cterm.get_terminal_size(); ok {
		cols, rows = w, h
	}

	forward := vmath.Vec3f{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
	right := vmath.Vec3f{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
	presented := 0
	running := true
	for running {
		if frame_limit > 0 && presented >= frame_limit {
			break
		}

		frame_start := time.now()
		before_move := camera.position
		input: [64]byte
		for {
			n, read_err := os.read(os.stdin, input[:])
			if read_err != nil || n == 0 {
				break
			}

			step := render.free_look_movement_speed(camera.position) * (1.0 / 30.0)
			index := 0
			for index < n {
				b := input[index]
				index += 1
				switch b {
				case 3:
					running = false
				case 27:
					if index < n && input[index] == '[' {
						index += 1
						if index < n {
							letter := input[index]
							index += 1
							switch letter {
							case 'A':
								camera.position += forward * step
							case 'B':
								camera.position -= forward * step
							case 'C':
								camera.position += right * step
							case 'D':
								camera.position -= right * step
							}
						}
					} else {
						running = false
					}
				case 'w':
					camera.position += forward * step
				case 's':
					camera.position -= forward * step
				case 'a':
					camera.position -= right * step
				case 'd':
					camera.position += right * step
				case 'e':
					camera.position.y += VERTICAL_SPEED * (1.0 / 30.0)
				case 'q':
					camera.position.y -= VERTICAL_SPEED * (1.0 / 30.0)
				}
				if !running {
					break
				}
			}
			if !running || n < len(input) {
				break
			}
		}
		if !running {
			break
		}

		if camera.position != before_move {
			dirty = true
		}

		resized := false
		if w, h, ok := cterm.get_terminal_size(); ok && (w != cols || h != rows) {
			cols, rows = w, h
			resized = true
			dirty = true
		}
		if !dirty {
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

		strings.builder_reset(&builder)
		if presented == 0 {
			strings.write_string(&builder, "\x1b[2J\x1b[?25l")
		} else if resized {
			strings.write_string(&builder, "\x1b[2J")
		}

		memory.present_tonemap(fb)
		terminal.encode_frame(&presenter, fb, cols, rows, &builder)
		if len(strings.to_string(builder)) > 0 {
			os.write(os.stdout, transmute([]byte)strings.to_string(builder))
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
