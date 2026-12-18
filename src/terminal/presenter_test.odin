package presenter

import "core:strings"
import "core:testing"
import "src:memory"

@(test)
test_encode_frame_exact_output :: proc(t: ^testing.T) {
	fb, err := memory.framebuffer_init(4, 2)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	copy(
		fb.color,
		[]u32{
			0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFFFF,
			0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF,
		},
	)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode_frame(&fb, 2, 1, &builder)
	expected :=
		"\x1b[H\x1b[38;2;255;0;0m\x1b[48;2;0;0;0m▀\x1b[38;2;0;0;255m▀\x1b[0m"
	testing.expect_value(t, strings.to_string(builder), expected)
}

@(test)
test_encode_frame_emits_escapes_once_per_color_run :: proc(t: ^testing.T) {
	fb, err := memory.framebuffer_init(4, 2)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFF336699
	}

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode_frame(&fb, 4, 1, &builder)
	encoded := strings.to_string(builder)
	testing.expect_value(t, strings.count(encoded, "\x1b[38;2;"), 1)
	testing.expect_value(t, strings.count(encoded, "\x1b[48;2;"), 1)
	testing.expect_value(t, strings.count(encoded, "▀"), 4)
	testing.expect(
		t,
		strings.has_prefix(encoded, "\x1b[H\x1b[38;2;51;102;153m\x1b[48;2;51;102;153m"),
		"uniform color run prefix",
	)
}
