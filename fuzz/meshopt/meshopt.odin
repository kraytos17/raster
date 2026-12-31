package meshopt_fuzz

import common "../common"
import "core:slice"
import "src:gltf/meshopt"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	if len(data) < 4 {
		return
	}

	mode := meshopt.Mode(data[0] % 3)
	filter := meshopt.Filter((data[0] >> 2) % 4)
	stride := int(data[1]) + 1
	count := (int(data[2]) | int(data[3]) << 8) % 4097
	if count * stride > 1 << 20 {
		return
	}

	src := data[4:]
	dst := make([]byte, count * stride)
	defer delete(dst)

	ok1 := meshopt.Decode(dst, src, count, stride, mode, filter)
	saved := make([]byte, len(dst))
	copy(saved, dst)
	slice.zero(dst)

	ok2 := meshopt.Decode(dst, src, count, stride, mode, filter)
	common.require(ok1 == ok2, "decode disagrees on success")
	common.require(ok1 == false || slice.equal(dst, saved), "decode is not deterministic")
	delete(saved)
}
