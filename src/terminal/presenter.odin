package presenter

import "core:fmt"
import "core:strings"
import "src:memory"

// Encodes one framebuffer into true-color ANSI half-block cells appended to
// `builder` (caller resets it per frame). Cell (cx, cy) shows pixel row
// cy*2 as foreground and row cy*2+1 as background via U+2580 (upper half
// block). Sampling is nearest-neighbor integer math; escape sequences are
// emitted only when the fg/bg color changes within a row.
encode_frame :: proc(fb: ^memory.Framebuffer, cols, rows: int, builder: ^strings.Builder) {
	if fb.width < 1 || fb.height < 1 || len(fb.color) == 0 {
		return
	}

	ncols := max(cols, 1)
	nrows := max(rows, 1)
	strings.write_string(builder, "\x1b[H")
	for cy in 0 ..< nrows {
		sy_top := min((cy * 2) * fb.height / (nrows * 2), fb.height - 1)
		sy_bot := min((cy * 2 + 1) * fb.height / (nrows * 2), fb.height - 1)
		prev_fg: u32 = 0x1_0000_00
		prev_bg: u32 = 0x1_0000_00
		for cx in 0 ..< ncols {
			sx := min(cx * fb.width / ncols, fb.width - 1)
			top := fb.color[sy_top * fb.width + sx]
			bot := fb.color[sy_bot * fb.width + sx]
			// Mask alpha into a sentinel bit so the first cell always emits.
			fg_key := top & 0x00FF_FFFF
			bg_key := bot & 0x00FF_FFFF
			if fg_key != prev_fg {
				fmt.sbprintf(
					builder,
					"\x1b[38;2;%d;%d;%dm",
					(fg_key >> 16) & 0xFF,
					(fg_key >> 8) & 0xFF,
					fg_key & 0xFF,
				)
				prev_fg = fg_key
			}
			if bg_key != prev_bg {
				fmt.sbprintf(
					builder,
					"\x1b[48;2;%d;%d;%dm",
					(bg_key >> 16) & 0xFF,
					(bg_key >> 8) & 0xFF,
					bg_key & 0xFF,
				)
				prev_bg = bg_key
			}
			strings.write_string(builder, "▀")
		}

		strings.write_string(builder, "\x1b[0m")
		if cy + 1 < nrows {
			strings.write_string(builder, "\r\n")
		}
	}
}
