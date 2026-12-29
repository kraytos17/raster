package framebuffer

import "base:intrinsics"
import "core:simd"
import "src:color"

// ACES fitted curve. Non-finite channels become 0 and inputs are clamped to
// [0, 65504] first, so huge finite values cannot overflow into NaN.
@(private = "file")
tonemap_lanes :: #force_inline proc "contextless" (v: simd.f32x8) -> simd.f32x8 {
	finite := simd.lanes_le(simd.abs(v), simd.f32x8(max(f32)))
	x := simd.clamp(simd.select(finite, v, simd.f32x8(0)), simd.f32x8(0), simd.f32x8(65504))
	return simd.clamp(color.aces(x), simd.f32x8(0), simd.f32x8(1))
}

// The three channels of eight interleaved pixels.
@(private = "file")
gather_channels :: #force_inline proc "contextless" (
	a, b, c: simd.f32x8,
) -> (
	red, green, blue: simd.f32x8,
) {
	low := simd.shuffle(a, b, 0, 3, 6, 9, 12, 15, 0, 0)
	red = simd.shuffle(low, c, 0, 1, 2, 3, 4, 5, 10, 13)
	low = simd.shuffle(a, b, 1, 4, 7, 10, 13, 0, 0, 0)
	green = simd.shuffle(low, c, 0, 1, 2, 3, 4, 8, 11, 14)
	low = simd.shuffle(a, b, 2, 5, 8, 11, 14, 0, 0, 0)
	blue = simd.shuffle(low, c, 0, 1, 2, 3, 4, 9, 12, 15)
	return
}

// pack_display of eight interleaved pixels.
@(private = "file")
pack_display_lanes :: #force_inline proc(a, b, c: simd.f32x8) -> simd.u32x8 {
	// Gather each channel, then tonemap and encode it in its lanes.
	red, green, blue := gather_channels(a, b, c)
	encode :: #force_inline proc(v: simd.f32x8) -> simd.u32x8 {
		return simd.u32x8((#simd[8]i32)(color.encode_lanes(tonemap_lanes(v))))
	}
	return(
		simd.u32x8(0xFF000000) |
		simd.shl(encode(red), simd.u32x8(16)) |
		simd.shl(encode(green), simd.u32x8(8)) |
		encode(blue) \
	)
}

@(private = "file")
pack_display :: #force_inline proc(r, g, b: f32) -> u32 {
	return(
		0xFF000000 |
		color.encode_byte(r) << 16 |
		color.encode_byte(g) << 8 |
		color.encode_byte(b) \
	)
}

// Tonemaps rows [y_begin, y_end) of the linear HDR plane into the u32 display
// buffer (exposure 1.0, sRGB encode + quantize). No-op in LDR mode. Disjoint
// row ranges may run concurrently.
tonemap_rows :: proc(fb: ^Framebuffer, y_begin, y_end: int) {
	if fb.hdr == nil {
		return
	}

	i := y_begin * fb.width
	end := y_end * fb.width
	// Flat areas, the background above all, repeat the same 8 pixels: a block
	// whose input bits equal the previous one's reuses its output. Comparing
	// bits keeps NaN and signed zero from matching anything else.
	previous: [3]#simd[8]u32
	repeatable := false
	for ; i + 8 <= end; i += 8 {
		source := ([^]f32)(raw_data(fb.hdr[i:]))
		input: [3]#simd[8]u32
		for k in 0 ..< 3 {
			input[k] = intrinsics.unaligned_load((^#simd[8]u32)(&source[k * 8]))
		}

		changed := (input[0] ~ previous[0]) | (input[1] ~ previous[1]) | (input[2] ~ previous[2])
		if repeatable && simd.reduce_or(changed) == 0 {
			copy(fb.color[i:i + 8], fb.color[i - 8:i])
			continue
		}

		previous, repeatable = input, true
		lanes: [3]simd.f32x8
		for k in 0 ..< 3 {
			lanes[k] = transmute(simd.f32x8)input[k]
		}

		pixels := pack_display_lanes(lanes[0], lanes[1], lanes[2])
		intrinsics.unaligned_store((^simd.u32x8)(raw_data(fb.color[i:][:8])), pixels)
	}
	for ; i < end; i += 1 {
		mapped := simd.to_array(
			tonemap_lanes(simd.f32x8{fb.hdr[i][0], fb.hdr[i][1], fb.hdr[i][2], 0, 0, 0, 0, 0}),
		)
		fb.color[i] = pack_display(mapped[0], mapped[1], mapped[2])
	}
}

// Writes rows [y_begin, y_end) of the HDR plane to `out`, an image of the same
// size, clamped to 0..1 but still linear, in bytes.
quantize_rows :: proc(fb: ^Framebuffer, out: []u32, y_begin, y_end: int) {
	i, end := y_begin * fb.width, y_end * fb.width
	for ; i + 8 <= end; i += 8 {
		source := ([^]f32)(raw_data(fb.hdr[i:]))
		lanes: [3]simd.f32x8
		for &lane, k in lanes {
			lane = intrinsics.unaligned_load((^simd.f32x8)(&source[k * 8]))
		}

		quantize :: #force_inline proc(v: simd.f32x8) -> simd.u32x8 {
			clamped := simd.clamp(v, simd.f32x8(0), simd.f32x8(1))
			return simd.u32x8((#simd[8]i32)(clamped * simd.f32x8(255) + simd.f32x8(0.5)))
		}

		red, green, blue := gather_channels(lanes[0], lanes[1], lanes[2])
		pixels :=
			simd.u32x8(0xFF000000) |
			simd.shl(quantize(red), simd.u32x8(16)) |
			simd.shl(quantize(green), simd.u32x8(8)) |
			quantize(blue)
		intrinsics.unaligned_store((^simd.u32x8)(raw_data(out[i:][:8])), pixels)
	}
	for ; i < end; i += 1 {
		r := u32(clamp(fb.hdr[i][0], 0, 1) * 255 + 0.5)
		g := u32(clamp(fb.hdr[i][1], 0, 1) * 255 + 0.5)
		b := u32(clamp(fb.hdr[i][2], 0, 1) * 255 + 0.5)
		out[i] = 0xFF000000 | r << 16 | g << 8 | b
	}
}

tonemap :: proc(fb: ^Framebuffer) {
	tonemap_rows(fb, 0, fb.height)
}

// Tonemaps rows [y_begin, y_end) of `out`, an image half the width and height
// of `fb`, from the HDR plane of `fb`. Each pixel is the mean of its four
// samples after the curve, so in the light the display emits. Disjoint row
// ranges may run concurrently.
supersample_rows :: proc(fb: ^Framebuffer, out: []u32, y_begin, y_end: int) {
	// The means of the four samples of four pixels, from their eight column
	// sums, encoded.
	encode :: #force_inline proc(sums: simd.f32x8) -> simd.u32x4 {
		pairs := simd.shuffle(sums, sums, 0, 2, 4, 6) + simd.shuffle(sums, sums, 1, 3, 5, 7)
		return simd.u32x4((#simd[4]i32)(color.encode_lanes(pairs * simd.f32x4(0.25))))
	}

	width := fb.width / 2
	for y in y_begin ..< y_end {
		top := fb.hdr[2 * y * fb.width:][:fb.width]
		bottom := fb.hdr[(2 * y + 1) * fb.width:][:fb.width]
		row := out[y * width:][:width]
		x := 0
		for ; x + 4 <= width; x += 4 {
			upper := ([^]f32)(raw_data(top[x * 2:]))
			lower := ([^]f32)(raw_data(bottom[x * 2:]))
			sums: [3]simd.f32x8
			for k in 0 ..< 3 {
				sums[k] =
					tonemap_lanes(intrinsics.unaligned_load((^simd.f32x8)(&upper[k * 8]))) +
					tonemap_lanes(intrinsics.unaligned_load((^simd.f32x8)(&lower[k * 8])))
			}

			red, green, blue := gather_channels(sums[0], sums[1], sums[2])
			pixels :=
				simd.u32x4(0xFF000000) |
				simd.shl(encode(red), simd.u32x4(16)) |
				simd.shl(encode(green), simd.u32x4(8)) |
				encode(blue)
			intrinsics.unaligned_store((^simd.u32x4)(raw_data(row[x:][:4])), pixels)
		}
		for ; x < width; x += 1 {
			upper, lower := top[x * 2], top[x * 2 + 1]
			a := simd.to_array(
				tonemap_lanes(
					simd.f32x8{upper[0], upper[1], upper[2], lower[0], lower[1], lower[2], 0, 0},
				),
			)

			upper, lower = bottom[x * 2], bottom[x * 2 + 1]
			b := simd.to_array(
				tonemap_lanes(
					simd.f32x8{upper[0], upper[1], upper[2], lower[0], lower[1], lower[2], 0, 0},
				),
			)

			mean: [3]f32
			for c in 0 ..< 3 {
				mean[c] = ((a[c] + b[c]) + (a[c + 3] + b[c + 3])) * 0.25
			}
			row[x] = pack_display(mean[0], mean[1], mean[2])
		}
	}
}
