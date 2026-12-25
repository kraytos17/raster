package meshprep

import "core:testing"
import "src:assets"
import "src:raster"
import "src:render/floor"
import "src:vmath"

@(private = "file")
SIZE :: 16

// Positions are clip coordinates, with w = z.
@(private = "file")
clip_vertex :: proc(
	user: ^int,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	return {pos = {position.x, position.y, 0.5 * position.z, position.z}}
}

// Prepares one index triple and marks the pixels it covers.
@(private = "file")
cover :: proc(
	t: ^testing.T,
	topology: assets.Mesh_Topology,
	a, b: vmath.Vec3,
) -> (
	covered: [SIZE][SIZE]bool,
	triangles: int,
) {
	mesh := assets.Mesh {
		topology = topology,
	}
	append(&mesh.positions, a, b)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{}, vmath.Vec2{})
	append(&mesh.indices, 0, 1, 1)
	defer {
		delete(mesh.positions)
		delete(mesh.normals)
		delete(mesh.uvs)
		delete(mesh.indices)
	}

	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	user := 0
	testing.expect(t, prepare_mesh(int, clip_vertex, &user, &mesh, SIZE, SIZE, 1, &prepared))
	depth: [SIZE * SIZE]f32
	Marks :: struct {
		covered: ^[SIZE][SIZE]bool,
	}
	marks := Marks{&covered}
	for &tri in prepared {
		raster.rasterize_triangle_quads(
			Marks,
			tri.setup,
			SIZE,
			SIZE,
			depth[:],
			&marks,
			proc(marks: ^Marks, x, y: int, quad: ^raster.Quad_Barycentrics) {
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) != 0 {
						marks.covered[y + lane / 2][x + lane % 2] = true
					}
				}
			},
		)
	}
	return covered, len(prepared)
}

@(test)
test_line_has_no_gaps :: proc(t: ^testing.T) {
	// Both directions, shallow and steep.
	for end in ([]vmath.Vec3{{0.75, 0.75, 1}, {0.75, -0.25, 1}}) {
		for swapped in ([2]bool{false, true}) {
			start := vmath.Vec3{-0.75, -0.6, 1}
			covered, _ := cover(t, .Lines, end if swapped else start, start if swapped else end)
			// Columns whose centers lie between the endpoints.
			for x in 2 ..< 14 {
				pixels := 0
				for y in 0 ..< SIZE {
					pixels += 1 if covered[y][x] else 0
				}
				testing.expectf(t, pixels >= 1, "column %d empty for %v", x, end)
				testing.expectf(t, pixels <= 2, "column %d has %d pixels", x, pixels)
			}
		}
	}
}

@(test)
test_point_covers_one_pixel :: proc(t: ^testing.T) {
	point := vmath.Vec3{0.3, -0.45, 1}
	covered, _ := cover(t, .Points, point, point)
	pixels := 0
	for row in covered {
		for pixel in row {
			pixels += 1 if pixel else 0
		}
	}
	testing.expect_value(t, pixels, 1)
}

@(test)
test_line_with_an_end_behind_the_eye_is_clipped :: proc(t: ^testing.T) {
	covered, triangles := cover(t, .Lines, {0, 0, 1}, {0.5, 0.25, -1})
	testing.expect(t, triangles > 0, "the visible part is prepared")
	// It leaves the center up and to the right.
	testing.expect(t, covered[SIZE / 2 - 1][SIZE / 2 + 1], "drawn towards the far end")
	testing.expect(t, !covered[SIZE / 2 + 1][SIZE / 2 - 3], "nothing on the other side")
}
