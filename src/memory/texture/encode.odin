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

// One word per bucket: the byte at its lower edge above the low SHIFT bits,
// which hold how far an input's own low bits are from carrying into the next
// byte. A bucket spans less than one byte, so adding the two and shifting gives
// the encoded byte.
@(private = "file")
bucket_step: [LAST_BUCKET - FIRST_BUCKET + 1]u32

@(private)
encode_srgb_reference :: proc(linear: f32) -> u32 {
	return quantize_channel(linear_to_srgb(linear) * 255)
}

@(init, private)
init_srgb_encode_table :: proc "contextless" () {
	context = {}
	for &entry, i in bucket_step {
		edge := (FIRST_BUCKET + u32(i)) << SHIFT
		byte := encode_srgb_reference(transmute(f32)edge)
		entry = byte << SHIFT
		// The first input of the next byte, if it lies in this bucket.
		low, high := edge, edge + 1 << SHIFT
		for low < high {
			middle := (low + high) / 2
			if encode_srgb_reference(transmute(f32)middle) > byte {
				high = middle
			} else {
				low = middle + 1
			}
		}
		entry += edge + 1 << SHIFT - low
	}
}

encode_srgb_byte :: #force_inline proc(linear: f32) -> u32 {
	// Zero (either sign), out-of-range and NaN take the reference path.
	if !(linear > 0 && linear <= 1) {
		return encode_srgb_reference(linear)
	}

	bits := transmute(u32)linear
	bucket := int(bits >> SHIFT) - int(FIRST_BUCKET)
	if bucket < 0 {
		return 0
	}
	return (bucket_step[bucket] + bits & (1 << SHIFT - 1)) >> SHIFT
}

// encode_srgb_byte in every lane, as whole numbers. NaN encodes to 0.
encode_srgb_lanes :: #force_inline proc(linear: $T/#simd[$N]f32) -> T {
	Bits :: #simd[N]u32
	// Everything below the first bucket encodes to 0, like its lower edge.
	lowest := T(transmute(f32)(FIRST_BUCKET << SHIFT))
	value := simd.select(simd.lanes_gt(linear, lowest), simd.min(linear, T(1)), lowest)
	bits := transmute(Bits)value
	buckets := simd.to_array(simd.shr(bits, Bits(SHIFT)) - Bits(FIRST_BUCKET))
	words: [N]u32
	// `value` lies in [lowest, 1], so the table is read inside its ends.
	#no_bounds_check for bucket, lane in buckets {
		words[lane] = bucket_step[bucket]
	}

	bytes := simd.shr(simd.from_array(words) + (bits & Bits(1 << SHIFT - 1)), Bits(SHIFT))
	return T((#simd[N]i32)(bytes))
}
