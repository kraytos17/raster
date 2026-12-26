package shade

import "core:testing"
import meshes "src:mesh"
import "src:raster"
import "src:vmath"

@(private = "file")
flat_vertex :: proc(
	user: ^vmath.Vec3,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	out := raster.Clip_Vertex {
		pos = {position.x + user.x, position.y, 0.5, 1},
	}
	for c in 0 ..< 4 {
		out.attrs[ATTR_TANGENT + c] = tangent[c]
	}
	return out
}

// A mesh without tangents, second uvs or colours gets neutral ones, and the
// clip stage counts where each triangle went.
@(test)
test_source_triangle_fills_missing_attributes_and_counts :: proc(t: ^testing.T) {
	mesh: meshes.Mesh
	defer {
		delete(mesh.positions)
		delete(mesh.uvs)
		delete(mesh.normals)
		delete(mesh.indices)
	}
	append(&mesh.positions, vmath.Vec3{0, 0, 0}, vmath.Vec3{0.5, 0, 0}, vmath.Vec3{0, 0.5, 0})
	append(&mesh.uvs, vmath.Vec2{}, vmath.Vec2{}, vmath.Vec2{})
	append(&mesh.normals, vmath.Vec3{}, vmath.Vec3{}, vmath.Vec3{})
	append(&mesh.indices, 0, 1, 2)
	offset: vmath.Vec3
	fan: raster.Clip_Fan
	stats: Stats_Local
	ok := clip_source_triangle(vmath.Vec3, flat_vertex, &offset, &mesh, 0, 1, &fan, &stats)
	testing.expect(t, ok)
	testing.expect_value(t, fan.count, 1)
	for vertex in fan.triangles[0] {
		for c in 0 ..< 4 {
			testing.expect_value(t, vertex.attrs[ATTR_COLOR + c], f32(1))
		}
		testing.expect_value(t, vertex.attrs[ATTR_UV1], f32(0))
		testing.expect_value(t, vertex.attrs[ATTR_TANGENT], f32(1))
		testing.expect_value(t, vertex.attrs[ATTR_TANGENT + 3], f32(1))
	}

	offset.x = 5 // wholly right of the frustum
	ok = clip_source_triangle(vmath.Vec3, flat_vertex, &offset, &mesh, 0, 1, &fan, &stats)
	testing.expect(t, ok)
	testing.expect_value(t, fan.count, 0)
	testing.expect_value(t, stats.source_triangles, 2)
	testing.expect_value(t, stats.clipped_triangles, 1)
	testing.expect_value(t, stats.frustum_rejected_triangles, 1)
}

@(test)
test_double_sided_back_faces_are_turned_to_the_viewer :: proc(t: ^testing.T) {
	front := [3]raster.Screen_Point{{0, 0}, {0, 4}, {4, 0}}
	back := [3]raster.Screen_Point{{0, 0}, {4, 0}, {0, 4}}
	cases := []struct {
		screen:       [3]raster.Screen_Point,
		double_sided: bool,
		turned:       bool,
	}{{front, true, false}, {back, false, false}, {back, true, true}}
	for c in cases {
		vertices: [3]raster.Clip_Vertex
		for &vertex, i in vertices {
			vertex.pos.x = f32(i)
			vertex.attrs[ATTR_NORMAL + 2] = 1
			vertex.attrs[ATTR_TANGENT] = 1
			vertex.attrs[ATTR_TANGENT + 3] = -1
		}
		screen := c.screen
		inverse_w, reverse_z := [3]f32{1, 2, 3}, [3]f32{4, 5, 6}
		fixup_backfacing(&vertices, &screen, &inverse_w, &reverse_z, c.double_sided)

		order := [3]int{0, 2, 1} if c.turned else [3]int{0, 1, 2}
		sign: f32 = -1 if c.turned else 1
		for from, i in order {
			testing.expect_value(t, screen[i], c.screen[from])
			testing.expect_value(t, vertices[i].pos.x, f32(from))
			testing.expect_value(t, inverse_w[i], f32(from + 1))
			testing.expect_value(t, reverse_z[i], f32(from + 4))
			testing.expect_value(t, vertices[i].attrs[ATTR_NORMAL + 2], sign)
			testing.expect_value(t, vertices[i].attrs[ATTR_TANGENT], sign)
			// Handedness is not a direction.
			testing.expect_value(t, vertices[i].attrs[ATTR_TANGENT + 3], f32(-1))
		}
	}
}
