package draco_fuzz

import common "../common"
import "src:gltf/draco"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	if len(data) == 0 {
		return
	}

	mesh := draco.decode(raw_data(data), len(data))
	if mesh == nil {
		return
	}

	defer draco.free(mesh)
	points := draco.points(mesh)
	faces := draco.faces(mesh)
	if points > 1 << 20 || faces > 1 << 20 {
		return
	}

	indices := make([]u32, faces * 3)
	defer delete(indices)
	if faces > 0 {
		draco.indices(mesh, raw_data(indices))
	}

	attrs := make([]byte, points * 12)
	defer delete(attrs)
	if points > 0 {
		draco.attribute(mesh, 0, 5126, 3, raw_data(attrs))
	}
}
