package escape

import "core:fmt"
import "core:strings"
import "core:testing"

@(test)
test_numbers_are_written_in_decimal_without_leading_zeros :: proc(t: ^testing.T) {
	// Both sides of each digit count, and of the three-digit table's end.
	values := []int{0, 7, 9, 10, 42, 99, 100, 105, 255, 999, 1000, 4096, 1234567, max(int)}
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	for value in values {
		want := fmt.tprintf("%d", value)

		strings.builder_reset(&builder)
		write_uint(&builder, value)
		testing.expect_value(t, strings.to_string(builder), want)

		strings.builder_reset(&builder)
		write_small_uint(&builder, value)
		testing.expect_value(t, strings.to_string(builder), want)
	}
}

@(test)
test_color_is_written_as_red_green_blue_after_the_prefix :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	// The top byte is not part of the color.
	write_color(&builder, "\x1b[38;2;", 0xFF01_64FE)
	write_color(&builder, "\x1b[48;2;", 0x0000_0000)
	testing.expect_value(t, strings.to_string(builder), "\x1b[38;2;1;100;254m\x1b[48;2;0;0;0m")
}

@(test)
test_tmux_wrap_doubles_escapes_only_after_start :: proc(t: ^testing.T) {
	Case :: struct {
		before, segment, want: string,
	}
	cases := []Case {
		{"\x1b[H", "\x1b_Gabc\x1b\\", "\x1b[H\x1bPtmux;\x1b\x1b_Gabc\x1b\x1b\\\x1b\\"},
		{"", "abc", "\x1bPtmux;abc\x1b\\"},
		{"pre", "", "pre\x1bPtmux;\x1b\\"},
	}
	for c in cases {
		builder := strings.builder_make()
		defer strings.builder_destroy(&builder)
		strings.write_string(&builder, c.before)
		strings.write_string(&builder, c.segment)
		tmux_wrap(&builder, len(c.before))
		testing.expect_value(t, strings.to_string(builder), c.want)
	}
}
