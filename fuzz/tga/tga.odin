package tga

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
	image, err := images.parse_tga(data)
	if err != .None {
		return
	}

	defer delete(image.pixels)
	bytes, bytes_err := images.serialize_tga(image)
	if bytes_err != .None {
		return
	}

	defer delete(bytes)
	again, again_err := images.parse_tga(bytes)
	if again_err != .None {
		common.require(false, "serialized tga does not parse")
	}

	defer delete(again.pixels)
	common.require(len(again.pixels) == len(image.pixels), "round trip changes length")
	for pixel, i in image.pixels {
		common.require(pixel == again.pixels[i], "round trip changes a pixel")
	}
}
