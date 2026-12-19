package presenter

import "core:strings"
import "core:testing"
import "src:memory"

@(private = "file")
encode_to_string :: proc(
	p: ^Presenter,
	fb: ^memory.Framebuffer,
	cols, rows: int,
) -> string {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode_frame(p, fb, cols, rows, &builder)
	return strings.clone(strings.to_string(builder))
}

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

	p := presenter_init()
	defer presenter_destroy(&p)
	encoded := encode_to_string(&p, &fb, 4, 1)
	defer delete(encoded)
	expected :=
		"\x1b[1;1H\x1b[38;2;255;0;0m\x1b[48;2;0;0;0m▀" +
		"\x1b[38;2;0;255;0m\x1b[48;2;255;255;255m▀" +
		"\x1b[38;2;0;0;255m\x1b[48;2;0;0;0m▀" +
		"\x1b[38;2;255;255;255m\x1b[48;2;255;255;255m▀"
	testing.expect_value(t, encoded, expected)
}

@(test)
test_encode_frame_box_average_and_letterbox :: proc(t: ^testing.T) {
	fb, err := memory.framebuffer_init(2, 2)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	copy(fb.color, []u32{0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFFFF0000})

	p := presenter_init()
	defer presenter_destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 1)
	defer delete(encoded)
	// Top subpixel averages all four source pixels (127,0,127);
	// bottom subpixel is letterbox (outside the 1px-high fit), sampled
	// from the framebuffer corner (red).
	expected := "\x1b[1;1H\x1b[38;2;127;0;127m\x1b[48;2;255;0;0m▀"
	testing.expect_value(t, encoded, expected)
}

@(test)
test_encode_frame_diff_and_resize :: proc(t: ^testing.T) {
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

	p := presenter_init()
	defer presenter_destroy(&p)

	first := encode_to_string(&p, &fb, 4, 1)
	defer delete(first)
	testing.expect(t, len(first) > 0, "first frame emits cells")

	second := encode_to_string(&p, &fb, 4, 1)
	defer delete(second)
	testing.expect_value(t, second, "")

	// Change exactly one source pixel (top row, second column).
	fb.color[1] = 0xFFFF00FF
	third := encode_to_string(&p, &fb, 4, 1)
	defer delete(third)
	testing.expect_value(t, strings.count(third, "▀"), 1)
	testing.expect(t, strings.contains(third, "\x1b[1;2H"), "single cell cursor move")
	testing.expect(t, strings.contains(third, "\x1b[38;2;255;0;255m"), "changed fg emitted")

	// Resize forces a full redraw at the new grid size.
	resized := encode_to_string(&p, &fb, 2, 1)
	defer delete(resized)
	testing.expect_value(t, strings.count(resized, "▀"), 2)
}
