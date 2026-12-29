package tty

import "core:math"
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
import inputs "src:term/input"
import "src:term/kitty"
import "src:vmath"

Size :: struct {
	cols, rows:     int,
	xpixel, ypixel: int,
	ok:             bool,
}

ENTER :: "\x1b[?1049h\x1b[?25l\x1b[2J"

ENTER_MOUSE :: "\x1b[?1000h\x1b[?1006h"

LEAVE_MOUSE :: "\x1b[?1006l\x1b[?1000l"

LEAVE :: "\x1b[0m\x1b[?1049l\x1b[?25h"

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
	supported := kitty_reply_ok("i=31")
	logs.debug(.Terminal, "kitty graphics: %v", supported)
	return supported
}

// Asks the terminal to load a one-pixel shared-memory image; only a terminal
// on this machine can.
kitty_shm_supported :: proc() -> bool {
	buffer: [64]u8
	name := kitty.shm_name(buffer[:], 0)
	if !kitty.shm_write(name, {0}) {
		return false
	}

	defer posix.shm_unlink(name)
	query := strings.builder_make(context.temp_allocator)
	if !kitty.shm_command(&query, "i=32,s=1,v=1,a=q,t=s,f=24", name) {
		return false
	}

	strings.write_string(&query, "\x1b[c")
	write_all_string(strings.to_string(query))
	supported := kitty_reply_ok("i=32")
	logs.debug(.Terminal, "images through shared memory: %v", supported)
	return supported
}

// Reads the reply to a graphics query followed by a device-attributes request.
kitty_reply_ok :: proc(id: string) -> bool {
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
raw_leave :: proc(mode: ^Raw_Mode, protocol: caps.Protocol, held_keys: bool) {
	if mode.active {
		if held_keys {
			// Waiting for the reply swallows releases still on their way, which
			// would otherwise be typed into the shell.
			write_all_string(inputs.DISABLE_HELD_KEYS + "\x1b[c")
			kitty_reply_ok("\x00")
		}

		posix.tcsetattr(mode.fd, .TCSANOW, &mode.saved)
		write_all_string(LEAVE_MOUSE)
	}
	if protocol == .Kitty {
		del_builder := strings.builder_make()
		kitty.delete_frame(&del_builder, 1)
		write_all_string(strings.to_string(del_builder))
		strings.builder_destroy(&del_builder)
	}
	write_all_string(LEAVE)
}

@(private)
select_term_protocol :: proc(
	protocol_override: string,
) -> (
	protocol: caps.Protocol,
	proto_forced: bool,
	sync_output: bool,
	wrap_tmux: bool,
) {
	protocol, proto_forced = caps.from_env(env_lookup_adapter)
	if protocol_override != "" {
		if p2, f2 := caps.from_override(protocol_override); f2 {
			protocol, proto_forced = p2, true
		}
	}

	sync_output = caps.sync_supported(env_lookup_adapter)
	_, wrap_tmux = os.lookup_env_alloc("TMUX", context.temp_allocator)
	return protocol, proto_forced, sync_output, wrap_tmux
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
			switch state.glyphs {
			case .Quadrant:
				state.glyphs = .Braille
			case .Braille:
				state.glyphs = .Half
			case .Half:
				state.glyphs = .Quadrant
			}
			cells.reset(pres)
		}
		if key != .Quit {
			state.dirty = true
		}
		if key != .Quit && key != .Toggle_Glyphs && key != .Next_Animation {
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
	forward := vmath.Vec3{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
	right := vmath.Vec3{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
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
