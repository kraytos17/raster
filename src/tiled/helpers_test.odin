package tiled

import meshes "src:mesh"
import "src:vmath"

// A triangle facing +z, `offset` along x.
triangle_mesh :: proc(z: f32 = 0, offset: f32 = 0, half: f32 = 0.8) -> meshes.Mesh {
	mesh: meshes.Mesh
	append(
		&mesh.positions,
		vmath.Vec3{offset - half, -half, z},
		vmath.Vec3{offset + half, -half, z},
		vmath.Vec3{offset, half, z},
	)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0.5, 1})
	append(&mesh.indices, 0, 1, 2)
	return mesh
}

// Appends a rectangle at depth z, facing +z, with a full UV square.
append_quad :: proc(mesh: ^meshes.Mesh, low, high: [2]f32, z: f32) {
	first := u32(len(mesh.positions))
	append(
		&mesh.positions,
		vmath.Vec3{low.x, low.y, z},
		vmath.Vec3{high.x, low.y, z},
		vmath.Vec3{high.x, high.y, z},
		vmath.Vec3{low.x, high.y, z},
	)
	normal := vmath.Vec3{0, 0, 1}
	append(&mesh.normals, normal, normal, normal, normal)
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{1, 1}, vmath.Vec2{0, 1})
	tangent := vmath.Vec4{1, 0, 0, 1}
	append(&mesh.tangents, tangent, tangent, tangent, tangent)
	append(&mesh.indices, first, first + 1, first + 2, first, first + 2, first + 3)
}
