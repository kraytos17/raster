package presenter

import base64 "core:encoding/base64"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:memory"

@(private = "file")
extract_payloads :: proc(t: ^testing.T, encoded: string) -> string {
	// Concatenates APC payloads (after ';', before ESC \) in order.
	parts := strings.split(encoded, "\x1b\\", context.temp_allocator)
	joined := strings.builder_make(context.temp_allocator)
	for part in parts {
		apc := strings.index(part, "_G")
		if apc < 0 {
			continue
		}
		rest := part[apc:]
		if semi := strings.index_byte(rest, ';'); semi >= 0 {
			strings.write_string(&joined, rest[semi + 1:])
		}
	}
	return strings.to_string(joined)
}

@(test)
test_kitty_encode_frame_structure :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	png_bytes := []byte{0x89, 'P', 'N', 'G', 1, 2, 3, 4, 5, 6, 7, 8}
	kitty_encode_frame(&builder, png_bytes, 1, 2, 2, 1, 1, 0, 0)
	out := strings.to_string(builder)
	testing.expect(
		t,
		strings.contains(out, "\x1b_Ga=T,f=100,i=1,s=2,h=2,c=1,r=1,m=0;"),
		"first chunk keys",
	)
	testing.expect(t, strings.count(out, "\x1b\\") >= 1, "chunk terminators")

	payload := extract_payloads(t, out)
	decoded, dec_err := base64.decode(payload, allocator = context.temp_allocator)
	testing.expect(t, dec_err == nil, "payload is valid base64")
	testing.expect(t, slice.equal(decoded, png_bytes), "payload round-trips input bytes")
}

@(test)
test_kitty_encode_frame_chunks_at_4096 :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	png_bytes := make([]byte, 9000, context.temp_allocator)
	for i in 0 ..< len(png_bytes) {
		png_bytes[i] = u8(i * 7)
	}
	kitty_encode_frame(&builder, png_bytes, 7, 10, 10, 3, 2, 0, 0)
	out := strings.to_string(builder)
	testing.expect(t, strings.contains(out, "i=7,s=10,h=10,c=3,r=2,m=1;"), "first chunk continues")
	payload := extract_payloads(t, out)
	testing.expect(t, len(payload) > 8192, "multi-chunk payload present")
	decoded, dec_err := base64.decode(payload, allocator = context.temp_allocator)
	testing.expect(t, dec_err == nil, "payload is valid base64")
	testing.expect(t, slice.equal(decoded, png_bytes), "payload round-trips input bytes")
}

@(test)
test_kitty_delete_frame :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	kitty_delete_frame(&builder, 1)
	testing.expect_value(t, strings.to_string(builder), "\x1b_Ga=d,i=1,d=I\x1b\\")
}

@(test)
test_iterm2_encode_frame_structure :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	png_bytes := []byte{0x89, 'P', 'N', 'G', 9, 8, 7}
	iterm2_encode_frame(&builder, png_bytes, 3, 2, 0, 0)
	out := strings.to_string(builder)
	testing.expect(
		t,
		strings.contains(out, "\x1b]1337;File=width=3;height=2;preserveAspectRatio=1:"),
		"osc prefix",
	)
	testing.expect(t, strings.has_suffix(out, "\x07"), "bel terminator")

	colon := strings.index_byte(out, ':')
	payload := out[colon + 1:len(out) - 1]
	decoded, dec_err := base64.decode(payload, allocator = context.temp_allocator)
	testing.expect(t, dec_err == nil, "payload is valid base64")
	testing.expect(t, slice.equal(decoded, png_bytes), "payload round-trips input bytes")
}

@(test)
test_encode_fb_png_roundtrip_dimensions :: proc(t: ^testing.T) {
	fb, err := memory.framebuffer_init(4, 2)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	for i in 0 ..< len(fb.color) {
		fb.color[i] = 0xFF336699
	}
	png_bytes, ok := encode_fb_png(&fb, 4, 2)
	testing.expect(t, ok, "png encodes")
	defer delete(png_bytes)
	testing.expect(t, len(png_bytes) > 8, "png nonempty")
	testing.expect_value(t, png_bytes[0], u8(0x89))
	testing.expect_value(t, string(png_bytes[1:4]), "PNG")
}
