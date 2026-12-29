package framebuffer

// A rolling hash of display pixels, for frame comparisons.
checksum :: proc(pixels: []u32) -> u64 {
	hash: u64
	for texel in pixels {
		hash = hash * 0x100000001B3 + u64(texel)
	}
	return hash
}
