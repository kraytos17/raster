package obj

import common "../common"
import meshes "src:mesh"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	mesh, err := meshes.parse_obj(string(data))
	if err != .None {
		return
	}

	defer meshes.destroy(&mesh)
	common.require(len(mesh.indices) > 0, "parsed mesh has faces")
	common.require(len(mesh.normals) == len(mesh.positions), "normals match positions")
	common.require(len(mesh.uvs) == len(mesh.positions), "uvs match positions")
	common.require(len(mesh.tangents) == len(mesh.positions), "tangents match positions")
	for index in mesh.indices {
		common.require(int(index) < len(mesh.positions), "index out of range")
	}

	chunks := meshes.make_chunks(&mesh, 64)
	common.require(meshes.valid_chunks(chunks[:], len(mesh.indices) / 3), "chunks invalid")
	delete(chunks)
}
