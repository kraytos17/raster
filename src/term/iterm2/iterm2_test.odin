package iterm2

import "core:encoding/base64"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:term/escape"

@(test)
test_iterm2_frame_clears_its_area_and_round_trips :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	png := []byte{0x89, 'P', 'N', 'G', 9, 8, 7}
	encode_frame(&builder, png, escape.Rect{x = 4, y = 5, w = 3, h = 2})
	out := strings.to_string(builder)

	// Both rows are blanked first, or a larger earlier image shows around it.
	head :=
		"\x1b[6;5H   \x1b[7;5H   \x1b[6;5H" +
		"\x1b]1337;File=width=3;height=2;preserveAspectRatio=1:"
	testing.expectf(t, strings.has_prefix(out, head), "got %q", out)
	testing.expect(t, strings.has_suffix(out, "\x07"), "bell terminator")

	payload := out[len(head):len(out) - 1]
	decoded, err := base64.decode(payload, allocator = context.temp_allocator)
	testing.expect(t, err == nil, "payload is base64")
	testing.expect(t, slice.equal(decoded, png), "payload round-trips")
}
