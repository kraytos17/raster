package presenter

import base64 "core:encoding/base64"
import "core:strings"

// Kitty graphics over POSIX shared memory (t=s): raw RGB24 is written to a
// named object and only its name crosses the pty. The terminal unlinks the
// objects it consumes; the ring below reclaims any it did not.

@(private)
SHM_RING :: 8

Kitty_Shm :: struct {
	sequence: u64,
	pending:  [SHM_RING]u64, // sequence numbers still possibly linked, 0 = none
}

// Escape sequence that names a shared-memory object in a graphics command.
kitty_shm_command :: proc(builder: ^strings.Builder, control: string, name: cstring) -> bool {
	encoded, err := base64.encode(
		transmute([]byte)string(name),
		allocator = context.temp_allocator,
	)
	if err != nil {
		return false
	}

	strings.write_string(builder, "\x1b_G")
	strings.write_string(builder, control)
	strings.write_byte(builder, ';')
	strings.write_string(builder, encoded)
	strings.write_string(builder, "\x1b\\")
	return true
}
