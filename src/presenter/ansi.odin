package presenter

import "core:strings"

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
@(private)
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

@(private)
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

@(private)
write_color :: proc(builder: ^strings.Builder, prefix: string, color: u32) {
	strings.write_string(builder, prefix)
	write_small_uint(builder, int((color >> 16) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int((color >> 8) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int(color & 0xFF))
	strings.write_byte(builder, 'm')
}
