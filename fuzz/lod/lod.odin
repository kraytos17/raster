package lod_fuzz

import common "../common"
import "core:slice"
import "src:lod"
import meshes "src:mesh"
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
	mesh := seeded_mesh(data)
	defer meshes.destroy(&mesh)

	dir := common.temp_dir()
	first, made_first := lod.build_chain(&mesh, dir)
	_ = made_first
	defer lod.destroy(&first)

	check_chain(&first, len(mesh.positions))
	second, _ := lod.build_chain(&mesh, dir)
	defer lod.destroy(&second)

	check_chain(&second, len(mesh.positions))
	if len(first.levels) > 0 && len(second.levels) > 0 {
		common.require(
			slice.equal(first.levels[0].indices[:], second.levels[0].indices[:]),
			"cache round trip keeps indices",
		)
	}
}

check_chain :: proc(chain: ^lod.Chain, vertex_count: int) {
	counts := 0
	for level in chain.levels {
		counts += 1
		common.require(len(level.indices) % 3 == 0, "index count is a multiple of 3")
		for index in level.indices {
			common.require(int(index) < vertex_count, "index in range")
		}
	}
	common.require(counts <= 6, "at most 6 levels")
}

// A dense mesh expanded from a small seed, so the input stays tiny.
seeded_mesh :: proc(data: []byte) -> meshes.Mesh {
	state: u64 = 0x9E3779B97F4A7C15
	for i, b in data {
		state = state ~ u64(b) << uint(8 * (i % 8))
		state *= 0xBF58476D1CE4E5B9
		state = state ~ (state >> 27)
	}

	next :: proc(state: ^u64) -> f32 {
		x := state^
		x = x ~ (x << 13)
		x = x ~ (x >> 7)
		x = x ~ (x << 17)
		state^ = x
		return f32(x >> 40) / (1 << 24) * 20 - 10
	}

	mesh := meshes.Mesh {
		topology = .Triangles,
	}

	reserve(&mesh.positions, 9000)
	reserve(&mesh.normals, 9000)
	reserve(&mesh.uvs, 9000)
	reserve(&mesh.tangents, 9000)
	reserve(&mesh.indices, 9000)
	for _ in 0 ..< 3000 {
		base := u32(len(mesh.positions))
		for v in 0 ..< 3 {
			append(&mesh.positions, {next(&state), next(&state), next(&state)})
			append(&mesh.normals, vmath.Vec3{0, 0, 1})
			append(&mesh.uvs, {f32(v), f32(v)})
			append(&mesh.tangents, vmath.Vec4{1, 0, 0, 1})
			append(&mesh.indices, base + u32(v))
		}
	}
	return mesh
}
