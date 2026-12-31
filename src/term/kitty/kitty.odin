package kitty

import "core:fmt"
import "core:strings"
import "src:term/escape"

// Kitty graphics protocol encoder (APC G, base64 PNG, 4096-char chunks).
// Reference: https://sw.kovidgoyal.net/kitty/graphics-protocol/

delete_frame :: proc(builder: ^strings.Builder, id: int) {
	fmt.sbprintf(builder, "\x1b_Ga=d,i=%d,d=I\x1b\\", id)
}

encode_frame :: proc(
	builder: ^strings.Builder,
	png_bytes: []byte,
	id: int,
	px_w, px_h: int,
	place: escape.Rect,
) {
	escape.move_cursor(builder, place.x, place.y)
	offset := 0
	first := true
	for offset < len(png_bytes) {
		chunk_len := min(3072, len(png_bytes) - offset)
		more := offset + chunk_len < len(png_bytes)
		m_flag := 1 if more else 0
		if first {
			fmt.sbprintf(
				builder,
				"\x1b_Ga=T,f=100,i=%d,s=%d,v=%d,c=%d,r=%d,m=%d;",
				id,
				px_w,
				px_h,
				place.w,
				place.h,
				m_flag,
			)
			first = false
		} else {
			fmt.sbprintf(builder, "\x1b_Gm=%d;", m_flag)
		}

		escape.append_base64(builder, png_bytes[offset:offset + chunk_len])
		strings.write_string(builder, "\x1b\\")
		offset += chunk_len
	}
}

QUERY :: "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\\x1b[c"

DELETE_FRAME_1 :: "\x1b_Ga=d,i=1,d=I\x1b\\"

Reply :: enum {
	Pending,
	Ok,
	Refused,
}

// The answer to `id` followed by OK, a trailing DA1 `c` for refusal, else pending.
read_reply :: proc(received: []byte, id: string) -> Reply {
	text := string(received)
	if idx := strings.index(text, id); idx >= 0 && strings.contains(text[idx:], "OK") {
		return .Ok
	}
	if len(received) >= 2 && received[len(received) - 1] == 'c' {
		return .Refused
	}
	return .Pending
}

// Builds the shared-memory probe query in `query`; the returned name is
// only valid while `buffer` lives. Ok is false when the object cannot be made.
shm_probe :: proc(query: ^strings.Builder, buffer: []u8) -> (name: cstring, ok: bool) {
	name = shm_name(buffer, 0)
	if !shm_write(name, {0}) {
		return "", false
	}
	shm_command(query, "i=32,s=1,v=1,a=q,t=s,f=24", name)
	strings.write_string(query, "\x1b[c")
	return name, true
}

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
