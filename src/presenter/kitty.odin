package presenter

import base64 "core:encoding/base64"
import "core:fmt"
import "core:strings"

// Kitty graphics protocol encoder (APC G, base64 PNG, 4096-char chunks).
// Reference: https://sw.kovidgoyal.net/kitty/graphics-protocol/

kitty_delete_frame :: proc(builder: ^strings.Builder, id: int) {
	fmt.sbprintf(builder, "\x1b_Ga=d,i=%d,d=I\x1b\\", id)
}

kitty_encode_frame :: proc(
	builder: ^strings.Builder,
	png_bytes: []byte,
	id: int,
	px_w, px_h: int,
	used_cols, used_rows: int,
	origin_col, origin_row: int,
) {
	encoded, encode_err := base64.encode(png_bytes, allocator = context.temp_allocator)
	if encode_err != nil {
		return
	}

	fmt.sbprintf(builder, "\x1b[%d;%dH", origin_row + 1, origin_col + 1)
	offset := 0
	first := true
	for offset < len(encoded) {
		chunk_len := min(4096, len(encoded) - offset)
		more := offset + chunk_len < len(encoded)
		m_flag := 1 if more else 0
		if first {
			fmt.sbprintf(
				builder,
				"\x1b_Ga=T,f=100,i=%d,s=%d,v=%d,c=%d,r=%d,m=%d;",
				id,
				px_w,
				px_h,
				used_cols,
				used_rows,
				m_flag,
			)
			first = false
		} else {
			fmt.sbprintf(builder, "\x1b_Gm=%d;", m_flag)
		}

		strings.write_string(builder, encoded[offset:offset + chunk_len])
		strings.write_string(builder, "\x1b\\")
		offset += chunk_len
	}
}
