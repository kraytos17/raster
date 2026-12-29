package escape

import "core:encoding/base64"
import "core:strings"
import "core:terminal/ansi"

// Zero-padded three-digit strings for 0..999.
@(private = "file")
digits3: [1000][3]u8

@(init, private = "file")
init_digits3 :: proc "contextless" () {
	context = {}
	for value in 0 ..< 1000 {
		digits3[value] = {u8('0' + value / 100), u8('0' + value / 10 % 10), u8('0' + value % 10)}
	}
}

// write_uint for values below 1000, without leading zeros.
write_small_uint :: proc(builder: ^strings.Builder, value: int) {
	if value >= 1000 {
		write_uint(builder, value)
		return
	}

	digits := digits3[value][:]
	if value >= 100 {
		strings.write_bytes(builder, digits)
	} else if value >= 10 {
		strings.write_bytes(builder, digits[1:])
	} else {
		strings.write_bytes(builder, digits[2:])
	}
}


write_uint :: proc(builder: ^strings.Builder, value: int) {
	digits: [20]u8
	at := len(digits)
	rest := value
	for {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
		rest /= 10
		if rest == 0 {
			break
		}
	}
	strings.write_bytes(builder, digits[at:])
}


Rect :: struct {
	x, y, w, h: int,
}

ENTER :: ansi.CSI + ansi.DECASB_ENTER + ansi.CSI + ansi.DECTCEM_HIDE + ansi.CSI + "2" + ansi.ED
LEAVE ::
	ansi.CSI + ansi.RESET + ansi.SGR + ansi.CSI + ansi.DECASB_EXIT + ansi.CSI + ansi.DECTCEM_SHOW

ENTER_MOUSE :: ansi.CSI + "?1000h" + ansi.CSI + "?1006h"
LEAVE_MOUSE :: ansi.CSI + "?1006l" + ansi.CSI + "?1000l"
SYNC_BEGIN :: ansi.CSI + "?2026h"
SYNC_END :: ansi.CSI + "?2026l"
FG_COLOR :: ansi.CSI + ansi.FG_COLOR_24_BIT + ";"
BG_COLOR :: ansi.CSI + ansi.BG_COLOR_24_BIT + ";"

move_cursor :: proc(builder: ^strings.Builder, col, row: int) {
	strings.write_string(builder, ansi.CSI)
	write_small_uint(builder, row + 1)
	strings.write_byte(builder, ';')
	write_small_uint(builder, col + 1)
	strings.write_byte(builder, 'H')
}

append_base64 :: proc(builder: ^strings.Builder, data: []byte) {
	start := len(builder.buf)
	non_zero_resize(&builder.buf, start + base64.encoded_len(data))
	_, _ = base64.encode_into_buf(builder.buf[start:], data)
}

// Wraps the builder segment appended since `start` in a tmux passthrough
// sequence: ESC P tmux; <segment with every ESC doubled> ESC \.
tmux_wrap :: proc(builder: ^strings.Builder, start: int) {
	prefix := "\x1bPtmux;"
	suffix := "\x1b\\"
	segment := builder.buf[start:]
	escapes := strings.count(string(segment), "\x1b")
	seg_len := len(segment)
	new_seg_len := seg_len + escapes
	resize(&builder.buf, len(builder.buf) + escapes + len(prefix) + len(suffix))
	dst := start + len(prefix) + new_seg_len - 1
	for src := start + seg_len - 1; src >= start; src -= 1 {
		b := builder.buf[src]
		builder.buf[dst] = b
		dst -= 1
		if b == 0x1B {
			builder.buf[dst] = b
			dst -= 1
		}
	}

	copy(builder.buf[start:start + len(prefix)], prefix)
	copy(builder.buf[start + len(prefix) + new_seg_len:], suffix)
}

write_color :: proc(builder: ^strings.Builder, prefix: string, color: u32) {
	strings.write_string(builder, prefix)
	write_small_uint(builder, int((color >> 16) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int((color >> 8) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int(color & 0xFF))
	strings.write_byte(builder, 'm')
}
