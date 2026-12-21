package presenter

import base64 "core:encoding/base64"
import "core:fmt"
import "core:strings"

// iTerm2 inline images protocol encoder (OSC 1337 File=, base64 PNG).
// Reference: https://iterm2.com/documentation-images.html

iterm2_encode_frame :: proc(
	builder: ^strings.Builder,
	png_bytes: []byte,
	used_cols, used_rows: int,
	origin_col, origin_row: int,
) {
	encoded, encode_err := base64.encode(png_bytes, allocator = context.temp_allocator)
	if encode_err != nil {
		return
	}
	// Clear the destination rect first so a previous (larger) image
	// cannot ghost through around the new one.
	for row in 0 ..< used_rows {
		fmt.sbprintf(builder, "\x1b[%d;%dH", origin_row + row + 1, origin_col + 1)
		for _ in 0 ..< used_cols {
			strings.write_byte(builder, ' ')
		}
	}

	fmt.sbprintf(builder, "\x1b[%d;%dH", origin_row + 1, origin_col + 1)
	fmt.sbprintf(
		builder,
		"\x1b]1337;File=width=%d;height=%d;preserveAspectRatio=1:",
		used_cols,
		used_rows,
	)

	strings.write_string(builder, encoded)
	strings.write_byte(builder, 0x07)
}
