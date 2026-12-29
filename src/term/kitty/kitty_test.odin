package kitty

import "core:encoding/base64"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:term/escape"

@(private = "file")
Chunk :: struct {
	control, payload: string,
}

// The graphics commands of `encoded`, in order.
@(private = "file")
chunks :: proc(encoded: string) -> [dynamic]Chunk {
	result := make([dynamic]Chunk, context.temp_allocator)
	rest := encoded
	for {
		start := strings.index(rest, "\x1b_G")
		if start < 0 {
			return result
		}

		rest = rest[start + 3:]
		end := strings.index(rest, "\x1b\\")
		if end < 0 {
			return result
		}

		control, _, payload := strings.partition(rest[:end], ";")
		append(&result, Chunk{control, payload})
		rest = rest[end + 2:]
	}
}

// Payloads are cut at 4096 characters, only the first command carries the image
// keys, and m=0 ends the transfer.
@(test)
test_kitty_frame_is_chunked_and_round_trips :: proc(t: ^testing.T) {
	// Base64 lengths under one chunk, exactly one, just over, and three.
	for size in ([]int{12, 3072, 3073, 9000}) {
		png := make([]byte, size, context.temp_allocator)
		for &b, i in png {
			b = u8(i * 7)
		}

		builder := strings.builder_make()
		defer strings.builder_destroy(&builder)
		encode_frame(&builder, png, 7, 20, 10, escape.Rect{x = 4, y = 5, w = 3, h = 2})
		out := strings.to_string(builder)
		testing.expectf(t, strings.has_prefix(out, "\x1b[6;5H\x1b_G"), "%d: cursor", size)

		list := chunks(out)
		testing.expect_value(t, len(list), (base64.encoded_len(png) + 4095) / 4096)
		payload := strings.builder_make(context.temp_allocator)
		for chunk, i in list {
			more := "m=1" if i + 1 < len(list) else "m=0"
			testing.expectf(t, strings.has_suffix(chunk.control, more), "%d: chunk %d", size, i)
			testing.expect(t, len(chunk.payload) <= 4096, "chunk within the protocol limit")
			if i > 0 {
				testing.expect_value(t, chunk.control, more)
			}
			strings.write_string(&payload, chunk.payload)
		}
		testing.expect(
			t,
			strings.has_prefix(list[0].control, "a=T,f=100,i=7,s=20,v=10,c=3,r=2,"),
			"first chunk keys",
		)

		decoded, err := base64.decode(
			strings.to_string(payload),
			allocator = context.temp_allocator,
		)
		testing.expect(t, err == nil, "payload is base64")
		testing.expectf(t, slice.equal(decoded, png), "%d bytes do not round-trip", size)
	}
}

@(test)
test_kitty_delete_frame_frees_the_image :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	delete_frame(&builder, 3)
	testing.expect_value(t, strings.to_string(builder), "\x1b_Ga=d,i=3,d=I\x1b\\")
}
