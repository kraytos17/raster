package tty

import "core:strings"
import "core:testing"
import "src:framebuffer"
import "src:term/caps"
import "src:term/cells"

// What two different frames in `protocol` are written as.
@(private = "file")
two_frames :: proc(
	t: ^testing.T,
	protocol: caps.Protocol,
	use_shm := false,
) -> (
	first, second: string,
) {
	frame, err := framebuffer.init(16, 12)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&frame)
	out: Output
	output_init(&out)
	defer output_destroy(&out)
	out.protocol = protocol
	out.use_shm = use_shm

	grid := Cell_Grid {
		cols   = 10,
		rows   = 6,
		aspect = 2,
	}
	encode_frame(&out, &frame, grid, .Quadrant, nil, frame.width, frame.height)
	first = strings.clone(strings.to_string(out.builder), context.temp_allocator)
	strings.builder_reset(&out.builder)
	for &pixel in frame.color {
		pixel = 0xFFFFFFFF
	}
	encode_frame(&out, &frame, grid, .Quadrant, nil, frame.width, frame.height)
	second = strings.clone(strings.to_string(out.builder), context.temp_allocator)
	return first, second
}

// Image protocols that scale into cells render those cells' pixels, the bottom
// row left free; everything else, and a terminal that reports no pixel size,
// follows the cell count.
@(test)
test_render_size_matches_the_terminal_pixels :: proc(t: ^testing.T) {
	sized := Cell_Grid {
		cols   = 200,
		rows   = 50,
		aspect = 20.0 / 9,
		xpixel = 1800,
		ypixel = 1000,
	}
	unsized := sized
	unsized.xpixel, unsized.ypixel = 0, 0
	by_cells: [2]int
	by_cells.x, by_cells.y = cells.render_size(sized.cols, sized.rows, sized.aspect)

	Case :: struct {
		protocol: caps.Protocol,
		grid:     Cell_Grid,
		want:     [2]int,
	}
	cases := []Case {
		{.Kitty, sized, {1800, 980}},
		{.ITerm2, sized, {1800, 980}},
		{.Sixel, sized, by_cells},
		{.Unicode, sized, by_cells},
		{.Kitty, unsized, by_cells},
	}
	for c in cases {
		width, height := render_size(c.protocol, c.grid)
		testing.expectf(t, [2]int{width, height} == c.want, "%v: %dx%d", c.protocol, width, height)
	}

	huge := Cell_Grid {
		cols   = 800,
		rows   = 200,
		aspect = 2,
		xpixel = 8000,
		ypixel = 4000,
	}
	width, height := render_size(.Kitty, huge)
	testing.expectf(t, width * height <= MAX_IMAGE_PIXELS, "%dx%d", width, height)
	testing.expectf(
		t,
		abs(f32(width) / f32(height) - 8000.0 / 3980) < 0.01,
		"%dx%d",
		width,
		height,
	)
}

@(test)
test_each_protocol_writes_its_own_kind_of_frame :: proc(t: ^testing.T) {
	Case :: struct {
		protocol: caps.Protocol,
		marker:   string,
	}
	cases := []Case {
		{.Unicode, "\x1b[48;2;"},
		{.Kitty, "\x1b_Ga=T,f=100,"},
		{.ITerm2, "\x1b]1337;File="},
		{.Sixel, "\x1bPq"},
	}
	for c in cases {
		first, second := two_frames(t, c.protocol)
		testing.expectf(t, strings.contains(first, c.marker), "%v: first frame", c.protocol)
		testing.expectf(t, strings.contains(second, c.marker), "%v: second frame", c.protocol)
	}
}

// Kitty images pile up unless the previous one is deleted before the next,
// however the pixels travel.
@(test)
test_kitty_replaces_the_previous_image :: proc(t: ^testing.T) {
	deletion := "\x1b_Ga=d,i=1,d=I\x1b\\"
	for use_shm in ([]bool{false, true}) {
		first, second := two_frames(t, .Kitty, use_shm)
		testing.expectf(t, !strings.contains(first, deletion), "shm %v: first", use_shm)
		testing.expectf(t, strings.has_prefix(second, deletion), "shm %v: second", use_shm)
		testing.expectf(t, strings.contains(second, ",t=s,") == use_shm, "shm %v: medium", use_shm)
	}
}
