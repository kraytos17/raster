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
	if points == 0 || points > 1 << 16 {
		return
	}

	// Every attribute in every glTF component type; a wrong component count is
	// refused by the shim.
	attrs := make([]byte, points * 4 * size_of(f32))
	defer delete(attrs)
	for id in u32(0) ..< 4 {
		for component_type in ([6]i32{5120, 5121, 5122, 5123, 5125, 5126}) {
			for components in u32(1) ..= 4 {
				draco.attribute(mesh, id, component_type, components, raw_data(attrs))
			}
		}
	}
}
