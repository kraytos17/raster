package kitty

// Kitty graphics over POSIX shared memory (t=s): raw RGB24 is written to a
// named object and only its name crosses the pty. The terminal unlinks the
// objects it consumes; the ring below reclaims any it did not.

import "core:strings"
import "src:term/escape"

@(private)
SHM_RING :: 8

Shm :: struct {
	sequence: u64,
	pending:  [SHM_RING]u64, // sequence numbers still possibly linked, 0 = none
}

// Escape sequence that names a shared-memory object in a graphics command.
shm_command :: proc(builder: ^strings.Builder, control: string, name: cstring) {
	strings.write_string(builder, "\x1b_G")
	strings.write_string(builder, control)
	strings.write_byte(builder, ';')
	escape.append_base64(builder, transmute([]byte)string(name))
	strings.write_string(builder, "\x1b\\")
}
