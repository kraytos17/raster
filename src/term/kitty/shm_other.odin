#+build !linux
#+build !darwin
#+build !netbsd
#+build !openbsd
#+build !freebsd
package kitty

// No POSIX shared memory here: callers fall back to sending image bytes.

import "core:strings"

shm_name :: proc(buffer: []u8, sequence: u64) -> cstring {
	return ""
}

shm_write :: proc(name: cstring, colors: []u32) -> bool {
	return false
}

shm_encode_frame :: proc(
	builder: ^strings.Builder,
	shm: ^Shm,
	colors: []u32,
	px_w, px_h: int,
	used_cols, used_rows: int,
	origin_col, origin_row: int,
) -> bool {
	return false
}

shm_destroy :: proc(shm: ^Shm) {  }
