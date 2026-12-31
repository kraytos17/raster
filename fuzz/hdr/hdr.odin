package hdr

import common "../common"
import rgbe "src:environment/radiance"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	pixels, width, height, err := rgbe.load(data)
	if err != .None {
		return
	}

	defer delete(pixels)
	common.require(len(pixels) == width * height, "pixel count matches dimensions")
	for pixel in pixels {
		for channel in pixel {
			common.require(channel == channel, "pixel channel is finite")
		}
	}
}
