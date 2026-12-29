package ui

import "core:c"
import "core:math"
import "vendor:sdl3"

Color :: [4]u8

@(private = "file")
CORNER_STEPS :: 8

// Points around the outline: each corner has both of its ends.
@(private = "file")
OUTLINE :: 4 * (CORNER_STEPS + 1)

fcolor :: proc(color: Color, alpha: f32) -> sdl3.FColor {
	return {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, alpha}
}

fill :: proc(renderer: ^sdl3.Renderer, x, y, w, h: f32, color: Color) {
	sdl3.SetRenderDrawColor(renderer, color.r, color.g, color.b, color.a)
	rect := sdl3.FRect{x, y, w, h}
	sdl3.RenderFillRect(renderer, &rect)
}

// A filled rectangle with round corners, its edge faded over one pixel.
rounded_rect :: proc(renderer: ^sdl3.Renderer, x, y, w, h, radius: f32, color: Color) {
	r := clamp(radius, 0.5, min(w, h) / 2)
	solid := fcolor(color, f32(color.a) / 255)

	clear := solid
	clear.a = 0

	// The middle, the inner outline, then the faded outer one.
	vertices: [1 + 2 * OUTLINE]sdl3.Vertex
	vertices[0] = {
		position = {x + w / 2, y + h / 2},
		color    = solid,
	}
	// Corner centres, counterclockwise on screen from the top right.
	centers := [4][2]f32 {
		{x + w - r, y + r},
		{x + r, y + r},
		{x + r, y + h - r},
		{x + w - r, y + h - r},
	}
	for center, corner in centers {
		for step in 0 ..= CORNER_STEPS {
			angle := (f32(corner) + f32(step) / CORNER_STEPS) * math.TAU / 4
			// Screen y grows downward.
			direction := [2]f32{math.cos(angle), -math.sin(angle)}
			i := 1 + corner * (CORNER_STEPS + 1) + step
			inner := center + direction * (r - 0.5)
			outer := center + direction * (r + 0.5)
			vertices[i] = {
				position = {inner.x, inner.y},
				color    = solid,
			}
			vertices[i + OUTLINE] = {
				position = {outer.x, outer.y},
				color    = clear,
			}
		}
	}

	indices: [OUTLINE * 9]c.int
	for i in 0 ..< OUTLINE {
		here, next := c.int(1 + i), c.int(1 + (i + 1) % OUTLINE)
		far_here, far_next := here + OUTLINE, next + OUTLINE
		triangles := [9]c.int{0, here, next, here, far_here, far_next, here, far_next, next}
		copy(indices[i * 9:][:9], triangles[:])
	}
	sdl3.RenderGeometry(
		renderer,
		nil,
		raw_data(vertices[:]),
		len(vertices),
		raw_data(indices[:]),
		len(indices),
	)
}
