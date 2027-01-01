#+build linux, darwin, freebsd, openbsd, netbsd
package logs

// A last line for a crash. The default action still follows, so a core dump is made
// as without it.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:sys/posix"

@(private = "file")
crash_file: posix.FD = -1

// SIGINT and SIGTERM are SDL's: it asks the window to close.
@(private = "file", rodata)
SIGNALS := [?]posix.Signal {
	.SIGSEGV,
	.SIGBUS,
	.SIGILL,
	.SIGFPE,
	.SIGABRT,
	posix.Signal(posix.SIGTRAP),
}

// A closed handle may be reused by another file; the crash line must not
// follow it there.
@(private)
forget_crash_file :: proc(handle: ^os.File) {
	if crash_file == posix.FD(os.fd(handle)) {
		crash_file = -1
	}
}

@(private)
install_crash_handler :: proc(handle: ^os.File) {
	if handle != nil {
		crash_file = posix.FD(os.fd(handle))
	}
	action := posix.sigaction_t {
		sa_flags = {.SIGINFO, .RESETHAND},
	}

	action.sa_sigaction = crashed
	posix.sigemptyset(&action.sa_mask)
	for signal in SIGNALS {
		posix.sigaction(signal, &action, nil)
	}
}

// Takes no lock and does not allocate: the thread may have stopped anywhere.
@(private = "file")
crashed :: proc "c" (signal: posix.Signal, info: ^posix.siginfo_t, _: rawptr) {
	context = runtime.default_context()
	name, meaning := "a signal", "unknown"
	#partial switch signal {
	case .SIGSEGV:
		name, meaning = "SIGSEGV", "invalid memory access"
	case .SIGBUS:
		name, meaning = "SIGBUS", "invalid memory access"
	case .SIGFPE:
		name, meaning = "SIGFPE", "arithmetic error"
	case .SIGABRT:
		name, meaning = "SIGABRT", "aborted"
	case:
		name = "SIGILL" if signal == .SIGILL else "SIGTRAP"
		meaning =
			"a failed check such as an index out of range, its text is on stderr, " +
			"or an unsupported CPU instruction"
	}

	// The kernel gives an address, other processes and abort() leave who they are.
	at_buffer: [64]u8
	at := ""
	if (^c.int)(&info.si_code)^ > 0 {
		at = fmt.bprintf(at_buffer[:], " at address %p", info.si_addr)
	} else if info.si_pid != posix.getpid() {
		meaning = fmt.bprintf(at_buffer[:], "sent by process %d", info.si_pid)
	}

	thread := string(thread_name[:thread_name_length])
	buffer: [512]u8
	line := fmt.bprintf(
		buffer[:],
		"raster-odin: crashed with %s (%s)%s on thread %s in frame %d\n",
		name,
		meaning,
		at,
		thread if thread != "" else "main",
		intrinsics.atomic_load_explicit(&frame, .Relaxed),
	)

	posix.write(posix.STDERR_FILENO, raw_data(line), len(line))
	if crash_file >= 0 {
		posix.write(crash_file, raw_data(line), len(line))
		posix.fsync(crash_file)
	}
	// Held back until this returns, then with its default action.
	posix.raise(signal)
}
