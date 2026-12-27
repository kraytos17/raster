package meshprep

import "base:intrinsics"
import "core:simd"
import meshes "src:mesh"
import "src:shade"
import "src:vmath"

// Triangles tested at a time by discard_early.
DISCARD_LANES :: 8

@(private = "file")
F32s :: #simd[DISCARD_LANES]f32

@(private = "file")
I32s :: #simd[DISCARD_LANES]i32

@(private = "file")
Mask :: #simd[DISCARD_LANES]u32

// What discard_early finds out about a run of triangles, one bit or lane each.
@(private)
Projected :: struct {
	dropped:   u32,
	unclipped: u32, // wholly in view and in front of the eye: the fields below hold
	turned:    u32, // back faces
	x, y:      [3][DISCARD_LANES]i32, // corners in sub-pixels
	inverse_w: [3][DISCARD_LANES]f32,
	z:         [3][DISCARD_LANES]f32,
	min_x:     [DISCARD_LANES]i32, // half-open box in pixels
	min_y:     [DISCARD_LANES]i32,
	max_x:     [DISCARD_LANES]i32,
	max_y:     [DISCARD_LANES]i32,
}

// Edges shorter than this, in sub-pixels, keep the area within 32 bits.
@(private = "file")
MAX_EXTENT :: 1 << 14

// Which of the `count` triangles from `first` on, one bit each, can be dropped
// from their positions alone: they lie outside the view, face away or cover no
// pixel centre. Dense models are mostly such triangles, and this spares them
// the rest of the vertex stage. A triangle that would draw a pixel is never
// dropped: every step repeats the scalar arithmetic of the triangle setup, and
// what the clipper has to decide is left to it.
@(private)
discard_early :: proc(
	mvp: vmath.Mat4,
	mesh: ^meshes.Mesh,
	first, count: int,
	width, height: int,
	guard_band: f32,
	double_sided: bool,
	stats: ^shade.Stats_Local,
	out: ^Projected,
) {
	corners: [3][3][DISCARD_LANES]f32 = ---
	for lane in 0 ..< DISCARD_LANES {
		// Lanes past the end repeat the last triangle and are masked off.
		at := (first + min(lane, count - 1)) * 3
		for corner in 0 ..< 3 {
			position := mesh.positions[mesh.indices[at + corner]]
			corners[corner][0][lane] = position.x
			corners[corner][1][lane] = position.y
			corners[corner][2][lane] = position.z
		}
	}

	finite := simd.lanes_eq(I32s(0), I32s(0))
	in_front, inside := finite, finite
	outside: [6]Mask = finite
	screen_x, screen_y: [3]I32s = ---, ---
	float_x, float_y: [3]F32s = ---, ---
	for corner in 0 ..< 3 {
		position := &corners[corner]
		x := simd.from_array(position[0])
		y := simd.from_array(position[1])
		z := simd.from_array(position[2])
		clip: [4]F32s = ---
		for c in 0 ..< 4 {
			clip[c] =
				F32s(mvp[0][c]) * x + F32s(mvp[1][c]) * y + F32s(mvp[2][c]) * z + F32s(mvp[3][c])
			finite &= simd.lanes_le(simd.abs(clip[c]), F32s(max(f32)))
		}

		zero, w := F32s(0), clip[3]
		band := F32s(guard_band) * w
		planes := [6]Mask {
			simd.lanes_lt(clip[0] + band, zero),
			simd.lanes_lt(band - clip[0], zero),
			simd.lanes_lt(clip[1] + band, zero),
			simd.lanes_lt(band - clip[1], zero),
			simd.lanes_lt(clip[2], zero),
			simd.lanes_lt(w - clip[2], zero),
		}
		for plane, i in planes {
			outside[i] &= plane
			inside &= ~plane
		}

		in_front &= simd.lanes_gt(w, zero)
		inverse_w := F32s(1) / w
		pixel_x := (clip[0] * inverse_w + F32s(1)) * F32s(0.5) * F32s(f32(width))
		pixel_y := (F32s(1) - clip[1] * inverse_w) * F32s(0.5) * F32s(f32(height))
		// Lanes outside the view may overflow here; they are not used.
		scale := F32s(f32(vmath.SUBPIXEL_SCALE))
		screen_x[corner] = I32s(simd.nearest(pixel_x * scale))
		screen_y[corner] = I32s(simd.nearest(pixel_y * scale))
		float_x[corner], float_y[corner] = pixel_x, pixel_y
		out.x[corner] = simd.to_array(screen_x[corner])
		out.y[corner] = simd.to_array(screen_y[corner])
		out.inverse_w[corner] = simd.to_array(inverse_w)
		out.z[corner] = simd.to_array(clip[2] * inverse_w)
	}

	left, right := span(screen_x)
	top, bottom := span(screen_y)
	out.min_x = simd.to_array(floor_pixel(left))
	out.min_y = simd.to_array(floor_pixel(top))
	out.max_x = simd.to_array(floor_pixel(right) + I32s(1))
	out.max_y = simd.to_array(floor_pixel(bottom) + I32s(1))
	small :=
		simd.lanes_lt(right - left, I32s(MAX_EXTENT)) &
		simd.lanes_lt(bottom - top, I32s(MAX_EXTENT))
	area :=
		(screen_x[1] - screen_x[0]) * (screen_y[2] - screen_y[0]) -
		(screen_y[1] - screen_y[0]) * (screen_x[2] - screen_x[0])

	away := simd.lanes_eq(area, I32s(0)) if double_sided else simd.lanes_ge(area, I32s(0))
	empty := small & away | misses_centers(left, right) | misses_centers(top, bottom)
	rejected: Mask
	for plane in outside {
		rejected |= plane
	}

	wanted := u32(1) << uint(count) - 1
	off_view := bits(finite & rejected) & wanted
	unseen := bits(finite & inside & in_front & empty) & wanted
	out.dropped = off_view | unseen
	out.unclipped = bits(finite & inside & in_front)
	// The sign that shade.fixup_backfacing goes by.
	float_area :=
		(float_x[1] - float_x[0]) * (float_y[2] - float_y[0]) -
		(float_y[1] - float_y[0]) * (float_x[2] - float_x[0])

	out.turned = bits(simd.lanes_gt(float_area, F32s(0))) if double_sided else 0
	stats.source_triangles += u64(intrinsics.count_ones(out.dropped))
	stats.frustum_rejected_triangles += u64(intrinsics.count_ones(off_view))
	stats.clipped_triangles += u64(intrinsics.count_ones(unseen))
}

// The corners of triangle `lane` of an unclipped run, turned to the front.
@(private)
projected_corners :: #force_inline proc(
	run: ^Projected,
	lane: int,
) -> (
	corners: [6]i32,
	inverse_w, z: [3]f32,
) {
	a, b, c := 0, 1, 2
	if run.turned & (1 << uint(lane)) != 0 {
		b, c = 2, 1
	}
	corners = {
		run.x[a][lane],
		run.y[a][lane],
		run.x[b][lane],
		run.y[b][lane],
		run.x[c][lane],
		run.y[c][lane],
	}

	inverse_w = {run.inverse_w[a][lane], run.inverse_w[b][lane], run.inverse_w[c][lane]}
	z = {run.z[a][lane], run.z[b][lane], run.z[c][lane]}
	return corners, inverse_w, z
}

// vmath.pixel_floor for every lane.
@(private = "file")
floor_pixel :: #force_inline proc(v: I32s) -> I32s {
	return simd.shr(v - I32s(vmath.SUBPIXEL_CENTER_OFFSET), Mask(vmath.SUBPIXEL_BITS))
}

@(private = "file")
bits :: #force_inline proc(mask: Mask) -> u32 {
	return u32(transmute(u8)simd.extract_msbs(mask))
}

@(private = "file")
span :: #force_inline proc(v: [3]I32s) -> (low, high: I32s) {
	return simd.min(v[0], simd.min(v[1], v[2])), simd.max(v[0], simd.max(v[1], v[2]))
}

// Whether no pixel centre lies in `low` to `high`, both included.
@(private = "file")
misses_centers :: #force_inline proc(low, high: I32s) -> Mask {
	first, last := floor_pixel(low), floor_pixel(high)
	center := simd.shl(first, Mask(vmath.SUBPIXEL_BITS)) + I32s(vmath.SUBPIXEL_CENTER_OFFSET)
	return simd.lanes_eq(first, last) & simd.lanes_ne(center, low)
}
