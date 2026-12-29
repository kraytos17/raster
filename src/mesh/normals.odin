package mesh

import "core:slice"
import "src:vmath"

@(private = "file")
Normal_Accum :: struct {
	mesh:        ^Mesh,
	accumulated: []vmath.Vec3, // of the vertices from `first` on
	first:       int,
}

@(private = "file")
accumulate_face_normal :: proc(ctx: ^Normal_Accum, i0, i1, i2: u32) {
	mesh := ctx.mesh
	face := vmath.cross(
		mesh.positions[i1] - mesh.positions[i0],
		mesh.positions[i2] - mesh.positions[i0],
	)
	for index in ([3]u32{i0, i1, i2}) {
		ctx.accumulated[int(index) - ctx.first] += face
	}
}

@(private = "file")
normal_from_faces :: proc(sum: vmath.Vec3) -> vmath.Vec3 {
	if vmath.length_squared(sum) == 0 {
		return {0, 0, 1}
	}
	return vmath.normalize(sum)
}

// Smooth normals for a vertex range from the triangles in `indices`, which
// refer to that range only.
recompute_normals :: proc(mesh: ^Mesh, indices: []u32, first, count: int) {
	accum := Normal_Accum {
		mesh        = mesh,
		accumulated = make([]vmath.Vec3, count, context.temp_allocator),
		first       = first,
	}

	for tri in slice.reinterpret([][3]u32, indices) {
		accumulate_face_normal(&accum, tri[0], tri[1], tri[2])
	}
	for sum, i in accum.accumulated {
		mesh.normals[first + i] = normal_from_faces(sum)
	}
}

// Smooth normals for the given vertex ranges from all of the mesh's triangles.
fill_missing_normals :: proc(mesh: ^Mesh, ranges: [][2]int) {
	accumulated := make([]vmath.Vec3, len(mesh.positions), context.temp_allocator)
	accum := Normal_Accum {
		mesh        = mesh,
		accumulated = accumulated,
	}

	for tri in slice.reinterpret([][3]u32, mesh.indices[:]) {
		accumulate_face_normal(&accum, tri[0], tri[1], tri[2])
	}
	for range_pair in ranges {
		for vertex in range_pair[0] ..< range_pair[1] {
			mesh.normals[vertex] = normal_from_faces(accumulated[vertex])
		}
	}
}
