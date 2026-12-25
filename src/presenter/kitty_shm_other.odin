#+build !linux
#+build !darwin
#+build !netbsd
#+build !openbsd
#+build !freebsd
package presenter

import "core:strings"

// No POSIX shared memory here: callers fall back to sending image bytes.

kitty_shm_name :: proc(buffer: []u8, sequence: u64) -> cstring {
	return ""
}

kitty_shm_write :: proc(name: cstring, colors: []u32) -> bool {
	return false
}

kitty_shm_encode_frame :: proc(
	builder: ^strings.Builder,
	shm: ^Kitty_Shm,
	colors: []u32,
	px_w, px_h: int,
	used_cols, used_rows: int,
	origin_col, origin_row: int,
) -> bool {
	return false
}

kitty_shm_destroy :: proc(shm: ^Kitty_Shm) {  }
