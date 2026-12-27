package tiled

// Variable-rate shading for pictures in motion. One pixel of each 2x2 quad is
// shaded first; where it differs little from those of the quads around it, the
// other three follow the gradient between them instead of being shaded. Edges,
// detailed textures, highlights and shadow borders differ, so they are shaded in
// full. The choice is made within the frame, so nothing lags behind the motion.

import "src:framebuffer"
import "src:shade"
import "src:texture"
import "src:vmath"

// Light below this counts as black when two colours are compared.
@(private = "file")
DARK :: 0.02

// Fewer quads than this are not worth a coarse pass.
@(private = "file")
FEWEST_QUADS :: 8

@(private = "file")
TILE_PIXELS :: TILE_QUADS * TILE_QUADS * 4

// Quads of a tile, one bit each.
@(private)
Quad_Set :: bit_set[0 ..< TILE_QUADS * TILE_QUADS;u64]

// Every second quad of every second row, shaded ahead of the others.
@(private = "file")
PROBES :: Quad_Set{0, 2, 4, 6, 16, 18, 20, 22, 32, 34, 36, 38, 48, 50, 52, 54}

// Shades the quads that one draw covers whole and returns them, or none where most
// of them would need every pixel anyway. Those smooth to within `contrast`, a share
// of their brightness, are shaded at one pixel only.
@(private)
shade_coarse_quads :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^shade.Shader,
	owner: u8,
	origin_x, origin_y: int,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	contrast: f32,
) -> (
	whole: Quad_Set,
) {
	for won, index in buffer.won {
		covered: u8
		for pixels, slot in won {
			if buffer.owners[index][slot] == owner {
				covered |= pixels
			}
		}
		if covered == 0xF {
			whole += {index}
		}
	}
	if card(whole) < FEWEST_QUADS {
		return {}
	}

	pixels: [TILE_PIXELS]u8 = ---
	shaded: [TILE_PIXELS]vmath.Vec3 = ---
	first: [TILE_QUADS * TILE_QUADS]vmath.Vec3 = ---
	probes := whole & PROBES
	for group in ([2]Quad_Set{probes, whole - probes}) {
		count := 0
		for index in group {
			pixels[count] = u8(index * 4)
			count += 1
		}

		shade_pixels(shader, owner, buffer, shading, pixels[:count], &shaded)
		for pixel, i in pixels[:count] {
			first[pixel / 4] = shaded[i]
		}
		if group == probes && detailed(&first, probes, contrast) {
			return {}
		}
	}

	count := 0
	for index in whole {
		column, row := index % TILE_QUADS, index / TILE_QUADS
		right_step, smooth_across := gradient(
			&first,
			index,
			1,
			column > 0 && index - 1 in whole,
			column < TILE_QUADS - 1 && index + 1 in whole,
			contrast,
		)
		down_step, smooth_down := gradient(
			&first,
			index,
			TILE_QUADS,
			row > 0 && index - TILE_QUADS in whole,
			row < TILE_QUADS - 1 && index + TILE_QUADS in whole,
			contrast,
		)

		color := first[index]
		store_pixel(fb, origin_x, origin_y, index * 4, color)
		if smooth_across && smooth_down {
			store_pixel(fb, origin_x, origin_y, index * 4 + 1, color + right_step)
			store_pixel(fb, origin_x, origin_y, index * 4 + 2, color + down_step)
			store_pixel(fb, origin_x, origin_y, index * 4 + 3, color + right_step + down_step)
			continue
		}
		for lane in 1 ..< 4 {
			pixels[count] = u8(index * 4 + lane)
			count += 1
		}
	}

	shade_pixels(shader, owner, buffer, shading, pixels[:count], &shaded)
	for pixel, i in pixels[:count] {
		store_pixel(fb, origin_x, origin_y, int(pixel), shaded[i])
	}
	return whole
}

@(private = "file")
store_pixel :: #force_inline proc(
	fb: ^framebuffer.Framebuffer,
	origin_x, origin_y, pixel: int,
	color: vmath.Vec3,
) {
	quad, lane := pixel / 4, pixel % 4
	x := origin_x + quad % TILE_QUADS * 2 + lane & 1
	y := origin_y + quad / TILE_QUADS * 2 + lane >> 1
	target := (^vmath.Vec3)(raw_data(fb.hdr[(y * fb.width + x) * 3:][:3]))
	target^ = {max(color.x, 0), max(color.y, 0), max(color.z, 0)}
}

// Shades pixels from anywhere in the tile, eight at a time: pixel i of `colors`
// is pixels[i], a quad's index times four plus the lane. Each has the mip level of
// its own triangle. All must show the draw `owner`; those of a quad come together.
@(private = "file")
shade_pixels :: proc(
	shader: ^shade.Shader,
	owner: u8,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	pixels: []u8,
	colors: ^[TILE_PIXELS]vmath.Vec3,
) {
	// A picture whose quads lie one after the other: four pixels of the list each.
	row: [2 * 4 * 3]f32 = ---
	picture := framebuffer.Framebuffer {
		width  = 4,
		height = 2,
		hdr    = row[:],
	}

	batch: shade.Quad_Batch = ---
	shade.quad_batch_init(&batch, &picture, shader, shading)
	quad: shade.Quad_Samples = ---
	sets: [2]texture.Quad_Derivatives
	last_quad, last_slot := -1, -1
	for start := 0; start < len(pixels); start += 4 {
		samples, mixed := shade.quad_batch_room(&batch)
		group := pixels[start:min(start + 4, len(pixels))]
		if len(group) < 4 {
			samples^ = {}
		}

		mixed[0].count, mixed[1].count = 0, 0
		mixed[0].of, mixed[1].of = 0, 0
		lanes := (^[shade.QUAD_SAMPLE_COUNT][4]f32)(samples)
		for pixel, lane in group {
			index := int(pixel / 4)
			won := &buffer.won[index]
			slot := 0
			for won[slot] & (1 << (pixel % 4)) == 0 {
				slot += 1
			}
			if other := index != last_quad || slot != last_slot; other || lane == 0 {
				if other {
					entry := &buffer.quads[index]
					shade.interpolate_quad(&quad, entry.vertices[slot], entry.weights[slot])
					sets[0] = texture.quad_derivatives(quad.uv)
					sets[1] = texture.quad_derivatives(quad.uv1) if batch.uses_uv1 else sets[0]
					last_quad, last_slot = index, slot
				}
				for &set, i in mixed {
					set.sets[set.count] = sets[i]
					set.count += 1
				}
			}

			values := (^[shade.QUAD_SAMPLE_COUNT][4]f32)(&quad)
			for &attribute, i in lanes {
				attribute[lane] = values[i][pixel % 4]
			}
			for &set in mixed {
				set.of[lane] = set.count - 1
			}
		}

		second := start / 4 % 2
		shade.quad_batch_add(
			&batch,
			{
				samples = samples,
				mixed = mixed,
				visible = 1 << uint(len(group)) - 1,
				x = 2 * second,
			},
		)
		if second == 1 || start + 4 >= len(pixels) {
			shade.quad_batch_flush(&batch)
			for i in start - 4 * second ..< start + len(group) {
				at := i % 8
				x := at / 4 * 2 + at & 1
				colors[i] = (^vmath.Vec3)(raw_data(row[((at >> 1 & 1) * 4 + x) * 3:][:3]))^
			}
		}
	}
}

// Whether most neighbours among the probes differ by more than `contrast`.
@(private = "file")
detailed :: proc(
	colors: ^[TILE_QUADS * TILE_QUADS]vmath.Vec3,
	probes: Quad_Set,
	contrast: f32,
) -> bool {
	pairs, smooth := 0, 0
	for index in probes {
		if index % TILE_QUADS < TILE_QUADS - 2 && index + 2 in probes {
			pairs += 1
			smooth += int(close(colors[index], colors[index + 2], contrast))
		}
		if index + 2 * TILE_QUADS < TILE_QUADS * TILE_QUADS && index + 2 * TILE_QUADS in probes {
			pairs += 1
			smooth += int(close(colors[index], colors[index + 2 * TILE_QUADS], contrast))
		}
	}
	return smooth * 2 < pairs
}

// The change from one pixel to the next along one axis, whose neighbours are
// `stride` quads away. Not ok without a neighbour or if one differs too much.
@(private = "file")
gradient :: #force_inline proc(
	colors: ^[TILE_QUADS * TILE_QUADS]vmath.Vec3,
	index, stride: int,
	has_before, has_after: bool,
	contrast: f32,
) -> (
	step: vmath.Vec3,
	ok: bool,
) {
	color := colors[index]
	before, after := color, color
	if has_before {
		before = colors[index - stride]
	}
	if has_after {
		after = colors[index + stride]
	}
	if !has_before && !has_after ||
	   !close(color, before, contrast) ||
	   !close(color, after, contrast) {
		return {}, false
	}
	return (after - before) * (0.25 if has_before && has_after else 0.5), true
}

@(private = "file")
close :: #force_inline proc(a, b: vmath.Vec3, contrast: f32) -> bool {
	for channel in 0 ..< 3 {
		if !(abs(a[channel] - b[channel]) <= contrast * (max(a[channel], b[channel]) + DARK)) {
			return false
		}
	}
	return true
}
