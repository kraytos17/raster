package raster

import cm "core:math"
import "core:simd"
import "src:vmath"

CLIP_PLANE_COUNT :: 6

CLIP_POLYGON_CAPACITY :: 12

CLIPPED_TRIANGLE_CAPACITY :: CLIP_POLYGON_CAPACITY - 2

// Floats of per-vertex shader attributes carried through clipping. Unused
// lanes stay zero. The diffuse/PBR floor shader needs 16 (uv 2, normal 3,
// position 3, light 4, tangent 4); the depth pass needs none.
CLIP_ATTR_CAPACITY :: 24

Clip_Plane :: enum u8 {
	Left,
	Right,
	Bottom,
	Top,
	Far,
	Near,
}

Clip_Error :: enum {
	None,
	Non_Finite_Vertex,
	Polygon_Capacity_Exceeded,
	Invalid_Intersection,
	Invalid_Survivor_W,
	Invalid_Guard_Band,
}

Clip_Vertex :: struct {
	pos:   vmath.Vec4,
	attrs: [CLIP_ATTR_CAPACITY]f32,
}

Clip_Fan :: struct {
	triangles: [CLIPPED_TRIANGLE_CAPACITY][3]Clip_Vertex,
	count:     int,
}

@(private = "file")
Clip_Polygon :: struct {
	vertices: [CLIP_POLYGON_CAPACITY]Clip_Vertex,
	size:     int,
}

F32_MIN_NORMAL :: 1.17549435e-38

// False for infinities, and for NaN because it fails every comparison.
@(private)
is_finite_f32 :: proc(value: f32) -> bool {
	return abs(value) <= max(f32)
}

is_finite_vec4 :: proc(value: vmath.Vec4) -> bool {
	lanes := simd.from_array(([4]f32)(value))
	return simd.reduce_and(simd.lanes_le(simd.abs(lanes), simd.f32x4(max(f32)))) != 0
}

// Signed distance to a plane; >= 0 is inside. Guard band widens X/Y only.
clip_plane_distance :: proc(point: vmath.Vec4, plane: Clip_Plane, guard_band: f32 = 1) -> f32 {
	switch plane {
	case .Left:
		return point.x + guard_band * point.w
	case .Right:
		return guard_band * point.w - point.x
	case .Bottom:
		return point.y + guard_band * point.w
	case .Top:
		return guard_band * point.w - point.y
	case .Far:
		return point.z
	case .Near:
		return point.w - point.z
	}
	return -1
}

// Bit i set when the point is outside plane i (Clip_Plane order).
clip_outcode :: proc(point: vmath.Vec4, guard_band: f32 = 1) -> u8 {
	scaled_w := guard_band * point.w
	code: u8
	if point.x + scaled_w < 0 { code |= 1 << 0 }
	if scaled_w - point.x < 0 { code |= 1 << 1 }
	if point.y + scaled_w < 0 { code |= 1 << 2 }
	if scaled_w - point.y < 0 { code |= 1 << 3 }
	if point.z < 0 { code |= 1 << 4 }
	if point.w - point.z < 0 { code |= 1 << 5 }
	return code
}

@(private = "file")
intersection_t :: proc(distance_a, distance_b: f32) -> f32 {
	return distance_a / (distance_a - distance_b)
}

// Pins the crossed coordinate exactly onto its plane so round-off cannot
// leave a survivor slightly outside.
@(private = "file")
snap_intersection_to_plane :: proc(point: ^vmath.Vec4, plane: Clip_Plane, guard_band: f32) {
	switch plane {
	case .Left:
		point.x = -guard_band * point.w
	case .Right:
		point.x = guard_band * point.w
	case .Bottom:
		point.y = -guard_band * point.w
	case .Top:
		point.y = guard_band * point.w
	case .Far:
		point.z = 0
	case .Near:
		point.z = point.w
	}
}

// Accepts a value within a few ulps outside [lower, upper] and clamps it in.
@(private = "file")
snap_roundoff_to_interval :: proc(value: ^f32, lower, upper: f32) -> bool {
	scale := max(max(abs(value^), abs(lower)), max(abs(upper), F32_MIN_NORMAL))
	tolerance := 4 * cm.F32_EPSILON * scale
	if value^ < lower {
		if lower - value^ > tolerance {
			return false
		}
		value^ = lower
	} else if value^ > upper {
		if value^ - upper > tolerance {
			return false
		}
		value^ = upper
	}
	return true
}

@(private = "file")
interpolate_edge :: proc(a, b: Clip_Vertex, t: f32) -> Clip_Vertex {
	result := a
	result.pos = vmath.lerp(a.pos, b.pos, t)
	result.attrs = vmath.lerp(a.attrs, b.attrs, t)
	return result
}

// Value-returning convenience wrapper. The render hot path uses the output
// form below so the large fixed-capacity fan is not copied through returns.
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

// Clips into caller-owned storage. On error, only `fan.count` is reset; the
// unused triangle slots are intentionally left untouched.
clip_triangle_into :: proc(
	a, b, c: Clip_Vertex,
	guard_band: f32,
	fan: ^Clip_Fan,
	shared_reject: ^bool = nil,
) -> Clip_Error {
	fan.count = 0
	if shared_reject != nil {
		shared_reject^ = false
	}
	if !is_finite_f32(guard_band) || guard_band < 1 {
		return .Invalid_Guard_Band
	}
	if !is_finite_vec4(a.pos) || !is_finite_vec4(b.pos) || !is_finite_vec4(c.pos) {
		return .Non_Finite_Vertex
	}

	code_a := clip_outcode(a.pos, guard_band)
	code_b := clip_outcode(b.pos, guard_band)
	code_c := clip_outcode(c.pos, guard_band)
	all_planes :: u8((1 << CLIP_PLANE_COUNT) - 1)
	common := all_planes & code_a & code_b & code_c
	combined := code_a | code_b | code_c
	if common != 0 {
		if shared_reject != nil {
			shared_reject^ = true
		}
		return .None // trivial reject
	}
	if combined == 0 {
		if a.pos.w <= 0 || b.pos.w <= 0 || c.pos.w <= 0 {
			return .Invalid_Survivor_W
		}

		fan.triangles[0] = {a, b, c}
		fan.count = 1
		return .None // trivial accept
	}

	input: Clip_Polygon
	input.vertices[0] = a
	input.vertices[1] = b
	input.vertices[2] = c
	input.size = 3
	for plane_index in 0 ..< CLIP_PLANE_COUNT {
		plane := Clip_Plane(plane_index)
		output: Clip_Polygon
		if input.size == 0 {
			break
		}

		previous := input.vertices[input.size - 1]
		previous_distance := clip_plane_distance(previous.pos, plane, guard_band)
		previous_inside := previous_distance >= 0
		for vertex_index in 0 ..< input.size {
			current := input.vertices[vertex_index]
			current_distance := clip_plane_distance(current.pos, plane, guard_band)
			current_inside := current_distance >= 0
			if current_inside != previous_inside {
				if output.size >= CLIP_POLYGON_CAPACITY {
					return .Polygon_Capacity_Exceeded
				}

				t := intersection_t(previous_distance, current_distance)
				if !is_finite_f32(t) || t < 0 || t > 1 {
					return .Invalid_Intersection
				}

				crossing := interpolate_edge(previous, current, t)
				snap_intersection_to_plane(&crossing.pos, plane, guard_band)
				output.vertices[output.size] = crossing
				output.size += 1
			}
			if current_inside {
				if output.size >= CLIP_POLYGON_CAPACITY {
					return .Polygon_Capacity_Exceeded
				}

				output.vertices[output.size] = current
				output.size += 1
			}

			previous = current
			previous_distance = current_distance
			previous_inside = current_inside
		}
		input = output
	}
	for index in 0 ..< input.size {
		point := input.vertices[index].pos
		if !is_finite_vec4(point) || point.w <= 0 {
			return .Invalid_Survivor_W
		}

		canonical := point
		if !snap_roundoff_to_interval(&canonical.x, -guard_band * point.w, guard_band * point.w) ||
		   !snap_roundoff_to_interval(&canonical.y, -guard_band * point.w, guard_band * point.w) ||
		   !snap_roundoff_to_interval(&canonical.z, 0, point.w) {
			return .Invalid_Survivor_W
		}
		input.vertices[index].pos = canonical
	}
	if input.size < 3 {
		return .None
	}
	if input.size - 2 > CLIPPED_TRIANGLE_CAPACITY {
		return .Polygon_Capacity_Exceeded
	}
	// Triangle fan around vertex 0.
	for index in 1 ..< input.size - 1 {
		fan.triangles[fan.count] = {
			input.vertices[0],
			input.vertices[index],
			input.vertices[index + 1],
		}
		fan.count += 1
	}
	return .None
}
