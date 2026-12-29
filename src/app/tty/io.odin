package tty

import "core:os"
import "core:strings"
import "core:sys/posix"
import cterm "core:terminal"
import "core:time"
import scenes "src:app/scene"
import cameras "src:camera"
import "src:logs"
import "src:term/caps"
import "src:term/cells"
import "src:term/escape"
import inputs "src:term/input"
import "src:term/kitty"

Size :: struct {
	cols, rows:     int,
	xpixel, ypixel: int,
	ok:             bool,
}

write_all_stdout :: proc(input: []byte) {
	bytes := input
	for len(bytes) > 0 {
		n, write_err := os.write(os.stdout, bytes)
		if write_err != nil || n == 0 {
			logs.error(.Terminal, "the terminal takes no more output: %v", write_err)
			break
		}
		bytes = bytes[n:]
	}
}

write_all_string :: proc(text: string) {
	write_all_stdout(transmute([]byte)text)
}

// Asks the terminal whether it supports the Kitty graphics protocol and
// waits up to 100 ms for the response (terminated by the DA1 reply).
// Response bytes are consumed here and never reach the input parser.
kitty_query_supported :: proc() -> bool {
	write_all_string(kitty.QUERY)
	supported := await_reply("i=31") == .Ok
	logs.debug(.Terminal, "kitty graphics: %v", supported)
	return supported
}

// Asks the terminal to load a one-pixel shared-memory image; only a terminal
// on this machine can.
kitty_shm_supported :: proc() -> bool {
	buffer: [64]u8
	query := strings.builder_make(context.temp_allocator)
	name, ok := kitty.shm_probe(&query, buffer[:])
	if !ok {
		return false
	}

	defer kitty.shm_remove(name)
	write_all_string(strings.to_string(query))
	supported := await_reply("i=32") == .Ok
	logs.debug(.Terminal, "images through shared memory: %v", supported)
	return supported
}

// Waits up to 100 ms for the reply to a graphics query (id) followed by a
// device-attributes request. Response bytes are consumed here and never
// reach the input parser.
await_reply :: proc(id: string) -> kitty.Reply {
	acc: [2048]u8
	acc_len := 0
	start := time.tick_now()
	for time.tick_since(start) < 100 * time.Millisecond {
		tmp: [256]u8
		n, read_err := os.read(os.stdin, tmp[:])
		if read_err == nil && n > 0 {
			take := min(n, len(acc) - acc_len)
			copy(acc[acc_len:acc_len + take], tmp[:take])
			acc_len += take
			switch kitty.read_reply(acc[:acc_len], id) {
			case .Ok:
				return .Ok
			case .Refused:
				return .Refused
			case .Pending:
			}
		} else {
			time.sleep(2 * time.Millisecond)
		}
	}
	return .Pending
}

// Swallows the releases still on their way so they are not typed into the shell.
drain_replies :: proc() {
	write_all_string(inputs.DISABLE_HELD_KEYS + "\x1b[c")
	_ = await_reply("\x00")
}

Raw_Mode :: struct {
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
raw_enter :: proc() -> Raw_Mode {
	mode := Raw_Mode {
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
		if !mode.active {
			logs.warn(.Terminal, "keys cannot be read one by one: %v", posix.errno())
		}
	}
	return mode
}

@(private)
raw_leave :: proc(mode: ^Raw_Mode, protocol: ^caps.Protocol, held_keys: ^bool) {
	if mode.active {
		if held_keys^ {
			drain_replies()
		}

		posix.tcsetattr(mode.fd, .TCSANOW, &mode.saved)
		write_all_string(escape.LEAVE_MOUSE)
	}
	if protocol^ == .Kitty {
		write_all_string(kitty.DELETE_FRAME_1)
	}
	write_all_string(escape.LEAVE)
}

@(private)
Input_State :: struct {
	camera:         cameras.Camera,
	camera_touched: bool,
	glyphs:         cells.Mode,
	dirty:          bool,
	running:        bool,
}

@(private)
poll_input :: proc(
	state: ^Input_State,
	scene: ^scenes.Scene,
	pres: ^cells.State,
	parser: ^inputs.Parser,
	keys: ^[dynamic]inputs.Key,
	dt: f32, // seconds since the last poll, for keys being held
) -> bool {
	input: [64]byte
	for {
		n, read_err := os.read(os.stdin, input[:])
		if read_err != nil || n == 0 {
			break
		}

		inputs.feed(parser, input[:n], keys)
		if n < len(input) {
			break
		}
	}

	inputs.tick(parser, keys, time.tick_now())
	speed := cameras.movement_speed(state.camera)
	step := speed * (1.0 / 30.0)
	for key in keys {
		switch key {
		case .Quit:
			state.running = false
		case .Forward, .Back, .Left, .Right, .Rise, .Fall:
			move(&state.camera, key, step)
		case .Wheel_Forward:
			move(&state.camera, .Forward, step * 2)
		case .Wheel_Back:
			move(&state.camera, .Back, step * 2)
		case .Next_Animation:
			scene.anim_index = (scene.anim_index + 1) % max(1, scene.anim_count)
			scene.anim_time = 0
		case .Toggle_Glyphs:
			state.glyphs = cells.NEXT_MODE[state.glyphs]
			cells.reset(pres)
		}
		if key != .Quit {
			state.dirty = true
		}
		if key in inputs.MOVES_CAMERA {
			state.camera_touched = true
		}
	}

	clear(keys)
	for key in parser.held {
		move(&state.camera, key, speed * dt)
		state.dirty, state.camera_touched = true, true
	}
	return !state.running
}

@(private = "file")
move :: proc(camera: ^cameras.Camera, key: inputs.Key, distance: f32) {
	forward, right := cameras.heading(camera.yaw)
	#partial switch key {
	case .Forward:
		camera.position += forward * distance
	case .Back:
		camera.position -= forward * distance
	case .Left:
		camera.position -= right * distance
	case .Right:
		camera.position += right * distance
	case .Rise:
		camera.position.y += distance
	case .Fall:
		camera.position.y -= distance
	}
}
