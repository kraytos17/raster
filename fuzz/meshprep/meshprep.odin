package meshprep_fuzz

import common "../common"
import meshes "src:mesh"
import "src:meshprep"
import "src:raster"
import "src:shade"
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

clip_vertex :: proc(
	user: ^int,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	_ = user
	_ = uv
	_ = normal
	_ = tangent
	return {pos = {position.x, position.y, 0.5 * position.z, position.z}}
}

target :: proc(data: []byte) {
	r := common.reader(data)
	mesh := random_mesh(&r, common.int_value(&r, 1, 256), 2)
	defer meshes.destroy(&mesh)

	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	user := 0
	if meshprep.prepare_mesh(int, clip_vertex, &user, &mesh, 64, 48, 1, &prepared) {
		for tri in prepared {
			for v in tri.vertices {
				common.require(v.pos.x == v.pos.x, "prepared x is finite")
				common.require(v.pos.y == v.pos.y, "prepared y is finite")
			}
		}
	}

	out: [dynamic]shade.Shadow_Triangle
	defer delete(out)
	mvp := vmath.IDENTITY
	_ = meshprep.prepare_depth_range(
		mvp,
		&mesh,
		64,
		48,
		0,
		len(mesh.indices),
		&out,
		common.bool_value(&r),
	)
}
