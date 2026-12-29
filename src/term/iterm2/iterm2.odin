package iterm2

// iTerm2 inline images protocol encoder (OSC 1337 File=, base64 PNG).
// Reference: https://iterm2.com/documentation-images.html

import "core:fmt"
import "core:strings"
import "src:term/escape"

encode_frame :: proc(
	builder: ^strings.Builder,
	png_bytes: []byte,
	place: escape.Rect,
) {
	// Clear the destination rect first so a previous (larger) image
	// cannot ghost through around the new one.
	for row in 0 ..< place.h {
		escape.move_cursor(builder, place.x, place.y + row)
		for _ in 0 ..< place.w {
			strings.write_byte(builder, ' ')
		}
	}

	escape.move_cursor(builder, place.x, place.y)
	fmt.sbprintf(
		builder,
		"\x1b]1337;File=width=%d;height=%d;preserveAspectRatio=1:",
		place.w,
		place.h,
	)

	escape.append_base64(builder, png_bytes)
	strings.write_byte(builder, 0x07)
}
