package raster

import "core:math"
import "core:testing"
import "src:vmath"

@(private = "file")
make_vertex :: proc(pos: vmath.Vec4, uv: [2]f32 = {}, color: [3]f32 = {}) -> Clip_Vertex {
	v := Clip_Vertex {
		pos = pos,
	}

	v.attrs[0] = uv.x
	v.attrs[1] = uv.y
	v.attrs[2] = color.x
	v.attrs[3] = color.y
	v.attrs[4] = color.z
	return v
}

@(private = "file")
inside_all_planes :: proc(p: vmath.Vec4) -> bool {
	for plane in Clip_Plane {
		if clip_plane_distance(p, plane) < 0 {
			return false
		}
	}
	return true
}

@(private = "file")
near_vec4 :: proc(a, b: vmath.Vec4, eps: f32 = 1e-6) -> bool {
	return(
		abs(a.x - b.x) < eps &&
		abs(a.y - b.y) < eps &&
		abs(a.z - b.z) < eps &&
		abs(a.w - b.w) < eps \
	)
}

@(test)
test_clipper_trivially_accepts_in_frustum :: proc(t: ^testing.T) {
	a := make_vertex({-0.5, -0.5, 0.25, 1}, {0, 0}, {1, 0, 0})
	b := make_vertex({0.5, -0.5, 0.5, 1}, {1, 0}, {0, 1, 0})
	c := make_vertex({0, 0.5, 0.75, 1}, {0.5, 1}, {0, 0, 1})

	fan, err := clip_triangle(a, b, c)
	testing.expect_value(t, err, Clip_Error.None)
	testing.expect_value(t, fan.count, 1)
	testing.expect_value(t, fan.triangles[0][0].pos.x, a.pos.x)
	testing.expect_value(t, fan.triangles[0][1].attrs[0], b.attrs[0])
	testing.expect_value(t, fan.triangles[0][2].attrs[4], c.attrs[4])
}

@(test)
test_clipper_trivially_rejects_each_plane :: proc(t: ^testing.T) {
	outside := [int(Clip_Plane.Near) + 1]vmath.Vec4 {
		{-2, 0, 0.5, 1}, // left
		{2, 0, 0.5, 1}, // right
		{0, -2, 0.5, 1}, // bottom
		{0, 2, 0.5, 1}, // top
		{0, 0, -0.5, 1}, // far (reverse-Z)
		{0, 0, 1.5, 1}, // near (reverse-Z)
	}
	for p, index in outside {
		a := make_vertex(p)
		fan, err := clip_triangle(a, a, a)
		testing.expect_value(t, err, Clip_Error.None)
		testing.expectf(t, fan.count == 0, "plane index %d not rejected", index)
	}
}

@(test)
test_clipper_intersects_every_canonical_plane :: proc(t: ^testing.T) {
	Crossing :: struct {
		outside, inside_a, inside_b, expected: vmath.Vec4,
	}
	cases := [int(Clip_Plane.Near) + 1]Crossing {
		{{-2, 0, 0.5, 1}, {0, -0.5, 0.5, 1}, {0.5, 0.5, 0.75, 1}, {-1, -0.25, 0.5, 1}},
		{{2, 0, 0.5, 1}, {0, -0.5, 0.5, 1}, {-0.5, 0.5, 0.75, 1}, {1, -0.25, 0.5, 1}},
		{{0, -2, 0.5, 1}, {-0.5, 0, 0.5, 1}, {0.5, 0.5, 0.75, 1}, {-0.25, -1, 0.5, 1}},
		{{0, 2, 0.5, 1}, {-0.5, 0, 0.5, 1}, {0.5, -0.5, 0.75, 1}, {-0.25, 1, 0.5, 1}},
		{{0, 0, -0.5, 1}, {-0.5, -0.5, 0.5, 1}, {0.5, 0.5, 0.75, 1}, {-0.25, -0.25, 0, 1}},
		{{0, 0, 1.5, 1}, {-0.5, -0.5, 0.5, 1}, {0.5, 0.5, 0.75, 1}, {-0.25, -0.25, 1, 1}},
	}

	for c, index in cases {
		// Attributes that equal the position stay equal to it when clipped.
		fan, err := clip_triangle(
			make_vertex(c.outside, c.outside.xy, {c.outside.z, 0, 0}),
			make_vertex(c.inside_a, c.inside_a.xy, {c.inside_a.z, 0, 0}),
			make_vertex(c.inside_b, c.inside_b.xy, {c.inside_b.z, 0, 0}),
		)
		testing.expect_value(t, err, Clip_Error.None)
		testing.expectf(
			t,
			fan.count == 2,
			"plane %d: expected 2 triangles, got %d",
			index,
			fan.count,
		)

		found := false
		for tri in 0 ..< fan.count {
			for corner in 0 ..< 3 {
				v := fan.triangles[tri][corner]
				p := v.pos
				testing.expectf(
					t,
					near_vec4({v.attrs[0], v.attrs[1], v.attrs[2], 1}, p),
					"plane %d: attributes %v at position %v",
					index,
					v.attrs[:3],
					p,
				)
				testing.expect(t, inside_all_planes(p), "clipped vertex inside frustum")
				testing.expect(t, p.w > 0, "clipped vertex has w > 0")
				if near_vec4(p, c.expected) {
					found = true
				}
			}
		}
		testing.expectf(t, found, "plane %d: boundary vertex not found", index)
	}
}

@(test)
test_clipper_handles_w_zero_without_dividing :: proc(t: ^testing.T) {
	behind := make_vertex({0, 0, -0.25, 0}, {0, 0}, {0, 0, 0})
	visible_a := make_vertex({-0.25, -0.25, 0.5, 1}, {1, 0}, {1, 0, 0})
	visible_b := make_vertex({0.25, 0.25, 0.5, 1}, {0, 1}, {0, 1, 0})

	fan, err := clip_triangle(behind, visible_a, visible_b)
	testing.expect_value(t, err, Clip_Error.None)
	testing.expect(t, fan.count >= 1, "at least one survivor")
	for tri in 0 ..< fan.count {
		for corner in 0 ..< 3 {
			p := fan.triangles[tri][corner].pos
			testing.expect(t, inside_all_planes(p), "survivor inside frustum")
			testing.expect(t, p.w > 0, "survivor w > 0")
		}
	}
}

@(test)
test_clipper_reports_errors :: proc(t: ^testing.T) {
	ok_b := make_vertex({0.5, 0, 0.5, 1})
	ok_c := make_vertex({0, 0.5, 0.5, 1})

	bad := make_vertex({math.inf_f32(1), 0, 0, 1})
	_, err := clip_triangle(bad, ok_b, ok_c)
	testing.expect_value(t, err, Clip_Error.Non_Finite_Vertex)

	// Common outcode across all three vertices: trivial reject, no error.
	out_a := make_vertex({2, 0, 0.5, 1})
	out_b := make_vertex({3, 0.25, 0.5, 1})
	out_c := make_vertex({4, -0.25, 0.5, 1})
	fan, reject_err := clip_triangle(out_a, out_b, out_c)
	testing.expect_value(t, reject_err, Clip_Error.None)
	testing.expect_value(t, fan.count, 0)

	// Only point satisfying all six inequalities at w = 0 is the origin.
	origin := make_vertex({0, 0, 0, 0})
	_, origin_err := clip_triangle(origin, origin, origin)
	testing.expect_value(t, origin_err, Clip_Error.Invalid_Survivor_W)
}

// Walls that run past the eye: the crossings near it carry the rounding errors of
// corners far away, which are large next to their own w.
@(test)
test_clipper_accepts_large_triangles_past_the_eye :: proc(t: ^testing.T) {
	walls := [4][3]vmath.Vec4 {
		{
			{26.45856, 0.011854649, 0.37782216, -3.9162493},
			{-6.3269796, 6.635304, 0.3759901, -2.7720118},
			{-6.3269815, -6.368318, 0.35993147, 7.257596},
		},
		{
			{52.65519, 4.695856, 0.3603665, 7.064093},
			{-3.051052, 11.852684, 0.36577725, 3.644784},
			{-3.051056, -12.302121, 0.3764373, -3.0917778},
		},
		{
			{17.168968, -14.274136, 0.37811857, -4.039653},
			{5.782914, -26.146423, 0.38549182, -8.581163},
			{-8.621344, 10.636451, 0.36264795, 5.4894047},
		},
		{
			{-5.093158, -1.6881874, 0.36904517, 1.5665237},
			{-2.3486328, 9.75568, 0.38276798, -7.0112305},
			{9.632531, -4.361892, 0.36583903, 3.5705972},
		},
	}
	for wall, i in walls {
		fan, err := clip_triangle(make_vertex(wall[0]), make_vertex(wall[1]), make_vertex(wall[2]))
		testing.expectf(t, err == .None, "wall %d: %v", i, err)
		testing.expectf(t, fan.count > 0, "wall %d is in view", i)
		for triangle in fan.triangles[:fan.count] {
			for corner in triangle {
				testing.expectf(t, inside_all_planes(corner.pos), "wall %d: %v", i, corner.pos)
				testing.expect(t, corner.pos.w > 0, "in front of the eye")
			}
		}
	}
}

@(test)
test_finite_check_rejects_nan_and_infinity_in_any_component :: proc(t: ^testing.T) {
	for good in ([]f32{0, -1, max(f32), min(f32), 1e-45}) {
		testing.expect(t, is_finite_f32(good), "finite value")
		testing.expect(t, is_finite_vec4({good, 1, -2, good}), "finite vector")
	}
	for bad in ([]f32{math.nan_f32(), -math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		testing.expect(t, !is_finite_f32(bad), "not a finite value")
		for component in 0 ..< 4 {
			point := vmath.Vec4{1, 2, 3, 4}
			point[component] = bad
			testing.expect(t, !is_finite_vec4(point), "not a finite vector")
		}
	}
}

@(test)
test_guard_band_widens_only_the_side_planes :: proc(t: ^testing.T) {
	inside_a := make_vertex({0, -0.25, 0.5, 1})
	inside_b := make_vertex({0.25, 0.25, 0.5, 1})
	for position in ([]vmath.Vec4{{-1.5, 0, 0.5, 1}, {1.5, 0, 0.5, 1}, {0, -1.5, 0.5, 1}}) {
		for p in ([]vmath.Vec4{position, {position.y, -position.x, 0.5, 1}}) {
			fan, err := clip_triangle(make_vertex(p), inside_a, inside_b, 2)
			testing.expect_value(t, err, Clip_Error.None)
			testing.expectf(t, fan.count == 1, "%v within the guard band: %d", p, fan.count)
			testing.expect_value(t, fan.triangles[0][0].pos, p)
		}
	}

	// Past the band the crossing lands on the band, not on the frustum, and the
	// attributes are taken at that same point.
	for side in ([]vmath.Vec4{{-4, 0, 0.5, 1}, {4, 0, 0.5, 1}, {0, -4, 0.5, 1}, {0, 4, 0.5, 1}}) {
		fan, err := clip_triangle(
			make_vertex(side, side.xy),
			make_vertex(inside_a.pos, inside_a.pos.xy),
			make_vertex(inside_b.pos, inside_b.pos.xy),
			2,
		)
		testing.expect_value(t, err, Clip_Error.None)
		reach: f32
		for triangle in fan.triangles[:fan.count] {
			for v in triangle {
				reach = max(reach, abs(v.pos.x), abs(v.pos.y))
				off := max(abs(v.attrs[0] - v.pos.x), abs(v.attrs[1] - v.pos.y))
				testing.expectf(t, off < 1e-6, "%v: attributes off by %v", side, off)
			}
		}
		testing.expectf(t, reach == 2, "%v clipped to %v", side, reach)
	}

	// Near and far are never widened.
	for z in ([]f32{-0.5, 1.5}) {
		p := vmath.Vec4{0, 0, z, 1}
		behind, _ := clip_triangle(make_vertex(p), make_vertex(p), make_vertex(p), 2)
		testing.expectf(t, behind.count == 0, "z %v rejected despite the guard band", z)
	}
}

@(test)
test_clipper_rejects_guard_bands_below_one_and_non_finite :: proc(t: ^testing.T) {
	v := make_vertex({0, 0, 0.5, 1})
	for band in ([]f32{0.5, 0, -1, math.nan_f32(), math.inf_f32(1)}) {
		fan := Clip_Fan {
			count = 3,
		}
		err := clip_triangle_into(v, v, v, band, &fan)
		testing.expectf(t, err == .Invalid_Guard_Band, "guard band %v: %v", band, err)
		testing.expect_value(t, fan.count, 0)
	}
}

// Only a triangle wholly outside one plane counts as frustum rejected.
@(test)
test_clipper_flags_shared_plane_rejection :: proc(t: ^testing.T) {
	outside := make_vertex({2, 0, 0.5, 1})
	inside := make_vertex({0, 0, 0.5, 1})
	fan: Clip_Fan
	rejected: bool
	testing.expect_value(
		t,
		clip_triangle_into(outside, outside, outside, 1, &fan, &rejected),
		Clip_Error.None,
	)
	testing.expect(t, rejected, "wholly outside")
	testing.expect_value(
		t,
		clip_triangle_into(outside, inside, inside, 1, &fan, &rejected),
		Clip_Error.None,
	)
	testing.expect(t, !rejected, "partly inside")
}

@(private = "file")
clip_triangle :: proc(
	a, b, c: Clip_Vertex,
	guard_band: f32 = 1,
) -> (
	fan: Clip_Fan,
	err: Clip_Error,
) {
	err = clip_triangle_into(a, b, c, guard_band, &fan)
	if err != .None {
		return {}, err
	}
	return fan, err
}
