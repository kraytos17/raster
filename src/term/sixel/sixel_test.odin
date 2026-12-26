package sixel

import "core:strings"
import "core:testing"
import executors "src:executor"
import "src:framebuffer"

@(private = "file")
Decoded :: struct {
	width, height: int,
	pixels:        [][3]int, // {-1, -1, -1} where nothing was drawn
	colors:        int, // palette entries defined
}

// Reads a decimal number at `at`.
@(private = "file")
number :: proc(data: string, at: ^int) -> (value: int) {
	for at^ < len(data) && data[at^] >= '0' && data[at^] <= '9' {
		value = value * 10 + int(data[at^] - '0')
		at^ += 1
	}
	return value
}

// A decoder for the subset the encoder writes.
@(private = "file")
decode_sixel :: proc(t: ^testing.T, out: string) -> (result: Decoded) {
	testing.expect(t, strings.has_prefix(out, "\x1bPq\"1;1;"), "header")
	testing.expect(t, strings.has_suffix(out, "\x1b\\"), "terminator")
	data := out[len("\x1bPq\"1;1;"):len(out) - 2]
	i := 0
	result.width = number(data, &i)
	i += 1
	result.height = number(data, &i)
	result.pixels = make([][3]int, result.width * result.height, context.temp_allocator)
	for &pixel in result.pixels {
		pixel = -1
	}

	palette: [256][3]int
	color, x, y: int
	for i < len(data) {
		run := 1
		switch data[i] {
		case '#':
			i += 1
			color = number(data, &i)
			if i < len(data) && data[i] == ';' {
				i += 1
				_ = number(data, &i) // color space: RGB in percent
				for c in 0 ..< 3 {
					i += 1
					palette[color][c] = (number(data, &i) * 255 + 50) / 100
				}
				result.colors += 1
			}
			continue
		case '$':
			x, i = 0, i + 1
			continue
		case '-':
			x, y, i = 0, y + 6, i + 1
			continue
		case '!':
			i += 1
			run = number(data, &i)
		}

		bits := int(data[i]) - 63
		i += 1
		for _ in 0 ..< run {
			for row in 0 ..< 6 {
				if bits >> uint(row) & 1 == 0 {
					continue
				}
				if x >= result.width || y + row >= result.height {
					testing.expectf(t, false, "pixel %d,%d out of bounds", x, y + row)
					return
				}
				result.pixels[(y + row) * result.width + x] = palette[color]
			}
			x += 1
		}
	}
	return result
}

@(private = "file")
make_fb :: proc(t: ^testing.T, width, height: int) -> framebuffer.Framebuffer {
	fb, err := framebuffer.init(width, height)
	testing.expect_value(t, err, framebuffer.Error.None)
	return fb
}

// A smooth image with far more colors than a palette holds.
@(private = "file")
fill_gradient :: proc(fb: ^framebuffer.Framebuffer) {
	for &pixel, i in fb.color {
		x, y := i % fb.width, i / fb.width
		r := u32(x * 255 / max(fb.width - 1, 1))
		g := u32(y * 255 / max(fb.height - 1, 1))
		pixel = 0xFF00_0000 | r << 16 | g << 8 | (r + g) / 2
	}
}

@(private = "file")
expect_pixels :: proc(t: ^testing.T, got: Decoded, want: []u32, tolerance: int) {
	testing.expect_value(t, len(got.pixels), len(want))
	wrong := 0
	for pixel, i in got.pixels {
		for c in 0 ..< 3 {
			if abs(pixel[c] - int(want[i] >> uint(16 - 8 * c) & 0xFF)) > tolerance {
				wrong += 1
				break
			}
		}
	}
	testing.expectf(t, wrong == 0, "%d of %d pixels are off", wrong, len(want))
}

@(private = "file")
encode :: proc(
	t: ^testing.T,
	fb: ^framebuffer.Framebuffer,
	px_w, px_h: int,
	state: ^State,
	executor: ^executors.Executor = nil,
) -> string {
	builder := strings.builder_make(context.temp_allocator)
	testing.expect(t, encode_frame(&builder, fb, px_w, px_h, state, executor), "encodes")
	return strings.to_string(builder)
}

// Two colors are kept exactly, over several bands and a partial last one.
@(test)
test_sixel_round_trips_pixels_across_bands :: proc(t: ^testing.T) {
	fb := make_fb(t, 7, 14)
	defer framebuffer.destroy(&fb)
	for &pixel, i in fb.color {
		pixel = 0xFFFF0000 if (i % 7 + i / 7) % 3 == 0 else 0xFF0000FF
	}

	state := init()
	defer destroy(state)
	got := decode_sixel(t, encode(t, &fb, 7, 14, state))
	testing.expect_value(t, [2]int{got.width, got.height}, [2]int{7, 14})
	testing.expect_value(t, got.colors, 2)
	expect_pixels(t, got, fb.color, 3)
}

@(test)
test_sixel_long_runs_are_compressed :: proc(t: ^testing.T) {
	fb := make_fb(t, 500, 6)
	defer framebuffer.destroy(&fb)
	for &pixel in fb.color {
		pixel = 0xFF00FF00
	}

	state := init()
	defer destroy(state)
	out := encode(t, &fb, 500, 6, state)
	testing.expectf(t, strings.contains(out, "!500~"), "no run length: %q", out)
	expect_pixels(t, decode_sixel(t, out), fb.color, 3)
}

@(test)
test_sixel_many_colors_stay_within_the_palette :: proc(t: ^testing.T) {
	fb := make_fb(t, 64, 64)
	defer framebuffer.destroy(&fb)
	fill_gradient(&fb)

	state := init()
	defer destroy(state)
	got := decode_sixel(t, encode(t, &fb, 64, 64, state))
	testing.expectf(t, got.colors > 64 && got.colors <= 256, "%d colors", got.colors)
	expect_pixels(t, got, fb.color, 20)
}

// Scaling down averages the covered pixels in linear light.
@(test)
test_sixel_resamples_to_the_requested_size :: proc(t: ^testing.T) {
	fb := make_fb(t, 4, 2)
	defer framebuffer.destroy(&fb)
	// Left half red, right half a black and white checkerboard.
	for &pixel, i in fb.color {
		pixel = 0xFFFF0000 if i % 4 < 2 else 0xFFFFFFFF if (i % 4 + i / 4) % 2 == 0 else 0xFF000000
	}

	state := init()
	defer destroy(state)
	got := decode_sixel(t, encode(t, &fb, 2, 1, state))
	expect_pixels(t, got, {0xFFFF0000, 0xFFBCBCBC}, 3)
}

// The palette is reused between frames, but not for ever and not across sizes.
@(test)
test_sixel_palette_follows_the_picture :: proc(t: ^testing.T) {
	fb := make_fb(t, 8, 6)
	defer framebuffer.destroy(&fb)
	state := init()
	defer destroy(state)
	for &pixel in fb.color {
		pixel = 0xFFFF0000
	}
	_ = encode(t, &fb, 8, 6, state)

	for &pixel in fb.color {
		pixel = 0xFF0000FF
	}
	out: string
	for _ in 0 ..< 40 {
		out = encode(t, &fb, 8, 6, state)
	}
	expect_pixels(t, decode_sixel(t, out), fb.color, 3)

	for &pixel in fb.color {
		pixel = 0xFF00FF00
	}
	resized := decode_sixel(t, encode(t, &fb, 4, 6, state))
	expect_pixels(t, resized, fb.color[:24], 3)
}

@(test)
test_sixel_on_an_executor_matches_serial :: proc(t: ^testing.T) {
	fb := make_fb(t, 101, 77)
	defer framebuffer.destroy(&fb)
	fill_gradient(&fb)

	executor: executors.Executor
	testing.expect(t, executors.init(&executor, 4), "executor")
	defer executors.destroy(&executor)
	serial, threaded := init(), init()
	defer destroy(serial)
	defer destroy(threaded)

	want := encode(t, &fb, 90, 70, serial)
	got := encode(t, &fb, 90, 70, threaded, &executor)
	testing.expect(t, got == want, "threads change the output")
}

@(test)
test_sixel_empty_size_is_refused :: proc(t: ^testing.T) {
	fb := make_fb(t, 2, 2)
	defer framebuffer.destroy(&fb)
	state := init()
	defer destroy(state)
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	for size in ([][2]int{{0, 2}, {2, 0}, {-1, 2}}) {
		testing.expectf(
			t,
			!encode_frame(&builder, &fb, size.x, size.y, state),
			"%v accepted",
			size,
		)
	}
	testing.expect_value(t, strings.builder_len(builder), 0)
}
