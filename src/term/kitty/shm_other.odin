#+build !linux
#+build !darwin
#+build !netbsd
#+build !openbsd
#+build !freebsd
package kitty

// No POSIX shared memory here: callers fall back to sending image bytes.

import "core:strings"
import "src:term/escape"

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
	place: escape.Rect,
) -> bool {
	return false
}

shm_remove :: proc(name: cstring) {  }

shm_destroy :: proc(shm: ^Shm) {  }
