package tty

import "core:strings"
import "core:testing"
import "src:framebuffer"
import "src:term/caps"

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

	grid := Cell_Grid{10, 6, 2}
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
