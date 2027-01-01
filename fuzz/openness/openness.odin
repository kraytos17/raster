package openness_fuzz

import common "../common"
import meshes "src:mesh"
import "src:openness"
import "src:vmath"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

@(private = "file")
random_mesh :: proc(r: ^common.Reader, triangles: int, spread: f32) -> meshes.Mesh {
	mesh := meshes.Mesh {
		topology = .Triangles,
	}

	reserve(&mesh.positions, triangles * 3)
	reserve(&mesh.normals, triangles * 3)
	reserve(&mesh.uvs, triangles * 3)
	reserve(&mesh.tangents, triangles * 3)
	reserve(&mesh.indices, triangles * 3)
	for _ in 0 ..< triangles {
		base := u32(len(mesh.positions))
		for _ in 0 ..< 3 {
			append(
				&mesh.positions,
				{
					common.f32_value(r, -spread, spread),
					common.f32_value(r, -spread, spread),
					common.f32_value(r, -spread, spread),
				},
			)
			append(
				&mesh.normals,
				vmath.normalize(
					{
						common.f32_value(r, -1, 1),
						common.f32_value(r, -1, 1),
						common.f32_value(r, -1, 1),
					},
				),
			)
			append(&mesh.uvs, {common.f32_value(r, 0, 2), common.f32_value(r, 0, 2)})
			append(&mesh.tangents, vmath.Vec4{1, 0, 0, 1})
			append(&mesh.indices, base + u32(len(mesh.indices) - int(base)))
		}
	}
	return mesh
}

target :: proc(data: []byte) {
	r := common.reader(data)
	mesh := random_mesh(&r, common.int_value(&r, 1, 24), 3)
	defer meshes.destroy(&mesh)
	volume := openness.build([]^meshes.Mesh{&mesh})
	defer openness.destroy(&volume)
	for cell in volume.cells {
		for component in cell {
			common.require(component == component, "openness is finite")
		}
	}
}
