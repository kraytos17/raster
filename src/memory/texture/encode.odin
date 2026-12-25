package texture

import "core:simd"

// Table-driven sRGB encode, bit-identical to
// `quantize_channel(linear_to_srgb(x) * 255)` for every f32.
// Bucket = float bit pattern >> SHIFT, covering [2^-13, 1].

@(private = "file")
SHIFT :: 15

@(private = "file")
FIRST_BUCKET :: u32(0x39000000) >> SHIFT

@(private = "file")
LAST_BUCKET :: u32(0x3F800000) >> SHIFT

// Encoded byte at the lower edge of each bucket.
@(private = "file")
bucket_byte: [LAST_BUCKET - FIRST_BUCKET + 1]u8

// Smallest input that encodes to at least `b`; [256] is unreachable.
@(private)
srgb_thresholds: [257]f32

@(private)
encode_srgb_reference :: proc(linear: f32) -> u32 {
	return quantize_channel(linear_to_srgb(linear) * 255)
}

@(init, private)
init_srgb_encode_tables :: proc "contextless" () {
	context = {}
	for b in 1 ..< 256 {
		low, high := u32(0), u32(0x3F800000)
		for low < high {
			middle := (low + high) / 2
			if encode_srgb_reference(transmute(f32)middle) >= u32(b) {
				high = middle
			} else {
				low = middle + 1
			}
		}
		srgb_thresholds[b] = transmute(f32)low
	}

	srgb_thresholds[256] = 2
	for i in 0 ..< len(bucket_byte) {
		edge := transmute(f32)((FIRST_BUCKET + u32(i)) << SHIFT)
		bucket_byte[i] = u8(encode_srgb_reference(edge))
	}
}

encode_srgb_byte :: #force_inline proc(linear: f32) -> u32 {
	// Zero (either sign), out-of-range and NaN take the reference path.
	if !(linear > 0 && linear <= 1) {
		return encode_srgb_reference(linear)
	}

	bits := transmute(u32)linear
	bucket := int(bits >> SHIFT) - int(FIRST_BUCKET)
	byte := u32(bucket_byte[bucket]) if bucket >= 0 else 0
	// A bucket spans less than one output byte, so one step is enough.
	return byte + u32(linear >= srgb_thresholds[byte + 1])
}

// encode_srgb_byte in every lane, as whole numbers. NaN encodes to 0.
encode_srgb_lanes :: #force_inline proc(linear: $T/#simd[$N]f32) -> T {
	Bits :: #simd[N]u32
	// Everything below the first bucket encodes to 0, like its lower edge.
	lowest := T(transmute(f32)(FIRST_BUCKET << SHIFT))
	value := simd.select(simd.lanes_gt(linear, lowest), simd.min(linear, T(1)), lowest)
	buckets := simd.to_array(simd.shr(transmute(Bits)value, Bits(SHIFT)) - Bits(FIRST_BUCKET))
	bytes: [N]i32
	next: [N]f32
	// `value` lies in [lowest, 1], so both tables are read inside their ends.
	#no_bounds_check for bucket, lane in buckets {
		byte := i32(bucket_byte[bucket])
		bytes[lane], next[lane] = byte, srgb_thresholds[byte + 1]
	}
	step := simd.select(simd.lanes_ge(value, simd.from_array(next)), T(1), T(0))
	return T(simd.from_array(bytes)) + step
}
