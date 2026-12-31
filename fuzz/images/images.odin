package images_fuzz

import common "../common"
import "src:images"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	pixels, width, height, err := images.decode(data)
	if err != .None {
		return
	}

	defer delete(pixels)
	common.require(width > 0 && height > 0, "decoded dimensions are positive")
	common.require(len(pixels) == width * height, "pixel count matches dimensions")
}
