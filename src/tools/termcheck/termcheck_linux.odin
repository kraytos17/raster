#+build linux
package termcheck

// Pty regression check of the terminal presenter. Runs ./bin/raster --terminal
// in a real pty once per protocol (forced through RASTER_TERM_PROTOCOL) and
// checks the protocol framing, that wheel and arrow storms never quit, that a
// resize redraws, that idle frames of a still scene emit nothing, and that a
// lone ESC quits and restores the terminal.

import "core:bytes"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"
import "src:gltf"
import "src:term/caps"
import "src:tools/decode"

@(private = "file")
RASTER :: "./bin/raster"

@(private = "file")
TIOCSWINSZ :: 0x5414

@(private = "file")
IMAGE_STARTS := #partial [caps.Protocol]string{.Kitty = "\x1b_Ga=T", .Sixel = "\x1bPq", .ITerm2 = "\x1b]1337;File="}

Session :: struct {
	master:   posix.FD,
	pid:      posix.pid_t,
	protocol: caps.Protocol,
	exited:   bool,
	status:   c.int,
	failures: ^int,
}

run :: proc(model: string) -> bool {
	animated := false
	if model != "" {
		submeshes, err := gltf.load(model)
		if err != .None {
			fmt.eprintfln("tools: could not load %s: %v", model, err)
			return false
		}

		defer gltf.destroy(&submeshes)
		for sub in submeshes {
			for part in sub.parts {
				animated ||= part.rig.has_anim
			}
		}
	}

	// Inside tmux every image is wrapped in a passthrough envelope.
	os.unset_env("TMUX")
	// A scenario is mostly waiting, so each protocol gets a process of its own
	// and they run at once.
	protocols := [?]caps.Protocol{.Unicode, .Kitty, .Sixel, .ITerm2}
	children: [len(protocols)]posix.pid_t
	for protocol, i in protocols {
		children[i] = posix.fork()
		if children[i] == 0 {
			failures := 0
			run_scenario(protocol, model, animated, &failures)
			posix._exit(0 if failures == 0 else 1)
		}
	}

	passed := true
	for child, i in children {
		status: c.int
		if child < 0 || posix.waitpid(child, &status, {}) != child || status != 0 {
			fmt.printfln("FAIL %s: scenario", protocols[i])
			passed = false
		}
	}
	return passed
}

@(private = "file")
check :: proc(s: ^Session, ok: bool, format: string, args: ..any) {
	// One write a line, as the scenarios share the output.
	message := fmt.tprintf(format, ..args)
	fmt.printfln("%s %s: %s", "ok  " if ok else "FAIL", caps.PROTOCOL_NAMES[s.protocol], message)
	s.failures^ += 0 if ok else 1
}

@(private = "file")
set_size :: proc(fd: posix.FD, rows, cols, xpixel, ypixel: u16) {
	size := [4]u16{rows, cols, xpixel, ypixel}
	linux.ioctl(linux.Fd(fd), TIOCSWINSZ, uintptr(&size))
}

// Starts the app with a new pty as its controlling terminal.
@(private = "file")
spawn :: proc(s: ^Session, model: string) -> bool {
	s.master = posix.posix_openpt({.RDWR, .NOCTTY})
	if s.master < 0 || posix.grantpt(s.master) != .OK || posix.unlockpt(s.master) != .OK {
		return false
	}

	set_size(s.master, 40, 120, 1200, 800)
	// Everything the child needs exists before the fork.
	slave_name := posix.ptsname(s.master)
	argv: [5]cstring
	argv[0] = RASTER
	argv[1] = "--terminal"
	if model != "" {
		argv[2] = "--gltf"
		argv[3] = strings.clone_to_cstring(model, context.temp_allocator)
	}

	s.pid = posix.fork()
	if s.pid == 0 {
		posix.close(s.master)
		posix.setsid()
		slave := posix.open(slave_name, {.RDWR})
		if slave < 0 {
			posix._exit(127)
		}

		posix.dup2(slave, 0)
		posix.dup2(slave, 1)
		posix.dup2(slave, 2)
		if slave > 2 {
			posix.close(slave)
		}

		posix.execv(RASTER, raw_data(argv[:]))
		posix._exit(127)
	}
	return s.pid > 0
}

// Everything the app writes during `duration`, or until it closes the pty.
@(private = "file")
drain :: proc(s: ^Session, duration: time.Duration) -> []byte {
	out := make([dynamic]byte, context.temp_allocator)
	chunk: [65536]byte
	start := time.tick_now()
	for time.tick_since(start) < duration {
		fds := [1]posix.pollfd{{fd = s.master, events = {.IN}}}
		if posix.poll(raw_data(fds[:]), 1, 50) <= 0 {
			continue
		}

		n := posix.read(s.master, raw_data(chunk[:]), len(chunk))
		if n <= 0 {
			break
		}
		append(&out, ..chunk[:n])
	}
	return out[:]
}

@(private = "file")
send :: proc(s: ^Session, text: string) {
	posix.write(s.master, raw_data(text), len(text))
}

@(private = "file")
alive :: proc(s: ^Session) -> bool {
	if !s.exited {
		s.exited = posix.waitpid(s.pid, &s.status, {.NOHANG}) != 0
	}
	return !s.exited
}

// The pty closes slightly before the child can be reaped.
@(private = "file")
wait_exit :: proc(s: ^Session, duration: time.Duration) -> bool {
	start := time.tick_now()
	for alive(s) && time.tick_since(start) < duration {
		time.sleep(10 * time.Millisecond)
	}
	return !alive(s)
}

@(private = "file")
contains :: proc(output: []byte, sequence: string) -> bool {
	return bytes.contains(output, transmute([]byte)sequence)
}

// Checks that the output draws with the protocol: the whole grid in cell mode,
// else an image and no cell glyphs.
@(private = "file")
check_drawn :: proc(s: ^Session, output: []byte, cols, rows: int, what: string) {
	image_start := IMAGE_STARTS[s.protocol]
	if image_start != "" {
		check(s, contains(output, image_start), "%s emits an image", what)
		if s.protocol == .Sixel {
			check(s, contains(output, ";2;"), "%s defines a palette", what)
		}

		no_glyphs := !contains(output, "▀") && !contains(output, "▘")
		check(s, no_glyphs, "%s has no cell glyphs", what)
		return
	}

	// Cells written before the last clear belong to the previous size.
	text := string(output)
	if clear_at := strings.last_index(text, "\x1b[2J"); clear_at >= 0 {
		text = text[clear_at:]
	}

	screen := decode.parse(text, context.temp_allocator)
	full := screen.cols == cols && screen.rows == rows && len(screen.cells) == cols * rows
	check(
		s,
		full,
		"%s draws the full %dx%d grid (got %dx%d, %d cells)",
		what,
		cols,
		rows,
		screen.cols,
		screen.rows,
		len(screen.cells),
	)
}

@(private = "file")
run_scenario :: proc(protocol: caps.Protocol, model: string, animated: bool, failures: ^int) {
	s := Session {
		protocol = protocol,
		failures = failures,
	}

	os.set_env("RASTER_TERM_PROTOCOL", caps.PROTOCOL_NAMES[protocol])
	defer os.unset_env("RASTER_TERM_PROTOCOL")
	// spawn sets s.master whether or not it succeeds.
	defer if s.master >= 0 {
		posix.close(s.master)
	}
	if !spawn(&s, model) {
		check(&s, false, "start %s in a pty", RASTER)
		return
	}
	defer if alive(&s) {
		posix.kill(s.pid, .SIGKILL)
		posix.waitpid(s.pid, &s.status, {})
	}

	startup := drain(&s, 2 * time.Second)
	enabled := contains(startup, "\x1b[?1049h") && contains(startup, "\x1b[?1006h")
	check(&s, enabled, "alternate screen and mouse reporting enabled")
	check_drawn(&s, startup, 120, 39, "startup")

	// What scrolling produces: SS3 arrows, CSI arrows, SGR wheel events.
	STORM ::
		"\x1bOA\x1bOA\x1bOA\x1bOA\x1bOA\x1bOA\x1bOB\x1bOB\x1bOB\x1b[A\x1b[A" +
		"\x1b[<64;5;5M\x1b[<64;5;5M\x1b[<64;5;5M\x1b[<64;5;5M\x1b[<65;5;5M\x1b[<65;5;5M"

	send(&s, STORM)
	moved := drain(&s, time.Second)
	check(&s, alive(&s), "alive after a wheel and arrow storm")
	check(&s, len(moved) > 0, "redraws after movement")

	send(&s, "\x1b")
	time.sleep(20 * time.Millisecond)
	send(&s, "[A")
	drain(&s, 300 * time.Millisecond)
	check(&s, alive(&s), "alive after a split ESC [ A")
	if protocol == .Unicode {
		send(&s, "g")
		toggled := drain(&s, 600 * time.Millisecond)
		check(&s, alive(&s) && len(toggled) > 0, "glyph toggle redraws without quitting")
		send(&s, "g")
		drain(&s, 400 * time.Millisecond)
	}

	set_size(s.master, 30, 80, 640, 540)
	resized := drain(&s, time.Second)
	check(&s, contains(resized, "\x1b[2J"), "resize clears the screen")
	check_drawn(&s, resized, 80, 29, "resize")
	check(&s, alive(&s), "alive after resize")
	// An animation may or may not change any pixel, so only a still scene has
	// a known idle output.
	if !animated {
		idle := drain(&s, time.Second)
		check(&s, len(idle) == 0, "idle emits nothing (got %d bytes)", len(idle))
	}

	send(&s, "\x1b")
	tail := drain(&s, 1500 * time.Millisecond)
	exited := wait_exit(&s, 2 * time.Second)
	check(&s, exited && s.status == 0, "lone ESC exits cleanly")
	restored :=
		contains(tail, "\x1b[?1049l") &&
		contains(tail, "\x1b[?25h") &&
		contains(tail, "\x1b[?1006l") &&
		(protocol != .Kitty || contains(tail, "\x1b_Ga=d"))
	check(&s, restored, "terminal state restored on exit")
}
