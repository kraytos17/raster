#+build !linux
package logs

import "core:os"

// TODO :- Crash handler for non-linux OS

@(private)
install_crash_handler :: proc(handle: ^os.File) {
}

@(private)
forget_crash_file :: proc(handle: ^os.File) {
}
