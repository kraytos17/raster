package ui

import "core:c"
import "core:math"
import "vendor:sdl3"

// The most frames a curve can show.
CURVE_POINTS :: 240

// The rate of each frame as a filled curve, in one call. `times` is a ring of
// milliseconds a frame, 0 for none, the oldest at `first`.
draw_curve :: proc(
	canvas: ^Canvas,
	times: []f32,
	first: int,
	left, bottom, width, height, highest: f32,
) {
	// For each frame the ground under it, then the four corners of the line to it, which
	// is as thick on a steep piece as on a level one.
	vertices: [CURVE_POINTS * 6]sdl3.Vertex
	indices: [(CURVE_POINTS - 1) * 12]c.int
	half := max(0.75 * canvas.scale, 0.6)
	count, drawn := 0, 0
	before: [2]f32
	for i in 0 ..< len(times) {
		ms := times[(first + i) % len(times)]
		if ms <= 0 {
			continue
		}

		here := [2]f32 {
			left + width * f32(i) / f32(len(times) - 1),
			bottom - height * min(1000 / ms / highest, 1),
		}

		v := count * 6
		vertices[v] = {
			position = {here.x, here.y},
			color    = fcolor(ACCENT, 0.30),
		}
		vertices[v + 1] = {
			position = {here.x, bottom},
			color    = fcolor(ACCENT, 0.06),
		}
		if count > 0 {
			step := here - before
			side := [2]f32{-step.y, step.x} * (half / max(math.hypot(step.x, step.y), 0.001))
			corners := [4][2]f32{before - side, before + side, here - side, here + side}
			for corner, k in corners {
				vertices[v + 2 + k] = {
					position = {corner.x, corner.y},
					color    = fcolor(ACCENT, 1),
				}
			}

			a, b, l := c.int(v - 6), c.int(v), c.int(v + 2)
			quads := [12]c.int{a, b, a + 1, b, b + 1, a + 1, l, l + 1, l + 2, l + 1, l + 3, l + 2}
			copy(indices[drawn:], quads[:])
			drawn += 12
		}

		before = here
		count += 1
	}
	if drawn > 0 {
		sdl3.RenderGeometry(
			canvas.renderer,
			nil,
			raw_data(vertices[:]),
			c.int(count * 6),
			raw_data(indices[:]),
			c.int(drawn),
		)
	}
}
