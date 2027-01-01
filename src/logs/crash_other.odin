#+build windows
package logs

import "core:os"
import "core:sys/windows"
import "core:terminal"

// Windows has no portable fatal-signal handler, so this only records that the
// process was terminated, through the same termination handler the terminal
// input uses. POSIX systems get the full handler in crash_posix.odin.

@(private = "file")
crash_file: ^os.File

@(private = "file")
crashed :: proc "contextless" (user_data: rawptr) -> bool {
	_ = user_data
	if crash_file != nil {
		line := "raster-odin: terminated by a signal\n"
		written: windows.DWORD
		windows.WriteFile(
			windows.HANDLE(crash_file.impl),
			raw_data(line),
			windows.DWORD(len(line)),
			&written,
			nil,
		)
	}
	return false
}

@(private)
install_crash_handler :: proc(handle: ^os.File) {
	crash_file = handle
	if handle != nil {
		terminal.set_termination_handler(crashed, nil)
	}
}

// A closed handle may be reused by another file; the crash line must not
// follow it there.
@(private)
forget_crash_file :: proc(handle: ^os.File) {
	if crash_file == handle {
		crash_file = nil
	}
}
