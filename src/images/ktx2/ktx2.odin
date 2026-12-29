// KTX2 (Basis Universal) texture decoding, through the C wrapper in native/
// (scripts/native.sh).
package ktx2

import "src:asset"
import "src:logs"

foreign import lib {"../../../bin/native/libraster_native.a", "system:libbasisu_encoder.a", "system:zstd", "system:stdc++"}

@(default_calling_convention = "c", private = "file")
foreign lib {
	rktx_info :: proc(data: [^]byte, size: uint, width, height: ^u32) -> b32 ---
	rktx_decode :: proc(data: [^]byte, size: uint, rgba: [^]byte, rgba_size: uint) -> b32 ---
}

is_ktx2 :: proc(data: []byte) -> bool {
	magic := [12]u8{0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, '\r', '\n', 0x1A, '\n'}
	return len(data) >= len(magic) && string(data[:len(magic)]) == string(magic[:])
}

// The finest level as R, G, B, A bytes, row by row from the top. The caller
// frees `pixels`.
decode :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	pixels: []byte,
	width, height: int,
	err: asset.Error,
) {
	wide, high: u32
	if len(data) == 0 || !rktx_info(raw_data(data), len(data), &wide, &high) {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"KTX2 of %d bytes: its header cannot be read",
			len(data),
		)
	}
	// The limits of the other image formats.
	if wide == 0 || high == 0 {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"KTX2 is %dx%d pixels, both sides must be at least 1",
			wide,
			high,
		)
	}
	if wide > 16384 || high > 16384 || u64(wide) * u64(high) > 64_000_000 {
		return nil, 0, 0, asset.fail(
			.Image,
			.UnsupportedGltf,
			"KTX2 is %dx%d pixels, allowed is up to 16384 per side and 64000000 in total",
			wide,
			high,
		)
	}

	out, alloc_err := make([]byte, int(wide) * int(high) * 4, allocator)
	if alloc_err != nil {
		return nil, 0, 0, asset.fail(
			.Image,
			.AllocationFailed,
			"KTX2 of %dx%d pixels: no memory for %d KB: %v",
			wide,
			high,
			int(wide) * int(high) * 4 / 1024,
			alloc_err,
		)
	}
	if !rktx_decode(raw_data(data), len(data), raw_data(out), len(out)) {
		delete(out, allocator)
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"KTX2 of %dx%d pixels, %d bytes: its data cannot be decoded",
			wide,
			high,
			len(data),
		)
	}

	logs.debug(.Image, "KTX2 %dx%d decoded from %d KB", wide, high, len(data) / 1024)
	return out, int(wide), int(high), .None
}
