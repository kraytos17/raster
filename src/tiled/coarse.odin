package tiled

// Variable-rate shading of a deferred tile. A 2x2 quad that one triangle covers
// is first shaded once, at its centre and at the quad's own texture level of
// detail. Where that colour is close to all the quads around it, the four pixels
// are interpolated from these centre samples; elsewhere, at edges, texture
// detail and highlights, they are shaded one by one as usual. Nothing is carried
// from frame to frame.

import "core:math"
import "core:simd"
import "src:framebuffer"
import "src:raster"
import "src:shade"
import "src:texture"
import "src:vmath"

// Largest difference between neighbouring quads that still counts as smooth,
// in display-like units of 0 to 1.
@(private = "file")
SMOOTH_LIMIT :: f32(0.016)

@(private = "file")
QUADS :: TILE_QUADS * TILE_QUADS

// Fills the smooth quads of the tile into the HDR plane and drops them from the
// buffer, leaving the rest to be shaded in full.
@(private)
shade_coarse :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^shade.Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
) {
	// The slot of each quad's only triangle, -1 where the quad is partly
	// covered or shared.
	slots: [QUADS]i8
	whole := 0
	for won, index in buffer.won {
		slots[index] = -1
		for pixels, slot in won {
			if pixels == 0xF {
				slots[index] = i8(slot)
				whole += 1
			}
		}
	}
	// A lone quad has nothing to be compared with.
	if whole < 2 {
		return
	}

	// A quad can be smooth only if every quad around it is whole. Samples are
	// taken for those candidates and their neighbours, and nowhere else.
	candidate, needed: [QUADS]bool
	for &possible, index in candidate {
		x, y := index % TILE_QUADS, index / TILE_QUADS
		// What lies beyond the tile is unknown, so its rim is never smooth.
		possible = x > 0 && y > 0 && x < TILE_QUADS - 1 && y < TILE_QUADS - 1
		if !possible {
			continue
		}
		for ny in y - 1 ..= y + 1 {
			for nx in x - 1 ..= x + 1 {
				possible &&= slots[ny * TILE_QUADS + nx] >= 0
			}
		}
		if !possible {
			continue
		}
		for ny in y - 1 ..= y + 1 {
			for nx in x - 1 ..= x + 1 {
				needed[ny * TILE_QUADS + nx] = true
			}
		}
	}

	// One sample for each quad, shaded four to a quad through the usual kernel
	// into an image with a pixel per quad.
	coarse: [QUADS * 3]f32
	target := framebuffer.Framebuffer {
		width  = TILE_QUADS,
		height = TILE_QUADS,
		hdr    = coarse[:],
	}

	batch: shade.Quad_Batch = ---
	shade.quad_batch_init(&batch, &target, shader, shading)
	for y := 0; y < TILE_QUADS; y += 2 {
		for x := 0; x < TILE_QUADS; x += 2 {
			corner := y * TILE_QUADS + x
			if !(needed[corner] ||
				   needed[corner + 1] ||
				   needed[corner + TILE_QUADS] ||
				   needed[corner + TILE_QUADS + 1]) {
				continue
			}

			samples := shade.quad_batch_samples(&batch)
			derivatives: [2]texture.Quad_Derivatives
			visible: u32
			for lane in 0 ..< 4 {
				index := (y + lane >> 1) * TILE_QUADS + x + lane & 1
				slot := slots[index]
				if slot < 0 {
					continue
				}

				entry := &buffer.quads[index]
				weights := entry.weights[slot]
				one: shade.Quad_Samples = ---
				if visible == 0 {
					// The level of detail of the pixels, not of the samples.
					shade.interpolate_quad(&one, entry.vertices[slot], weights)
					derivatives[0] = texture.quad_derivatives(one.uv)
					derivatives[1] =
						texture.quad_derivatives(one.uv1) if batch.uses_uv1 else derivatives[0]
				}
				for &weight in weights {
					weight = simd.f32x4(simd.reduce_add_ordered(weight) * 0.25)
				}

				shade.interpolate_quad(&one, entry.vertices[slot], weights)
				if visible == 0 {
					samples^ = one
				} else {
					mask := simd.u32x4{1, 2, 4, 8} & simd.u32x4(u32(1) << uint(lane))
					merge_samples(samples, &one, simd.lanes_ne(mask, simd.u32x4(0)))
				}
				visible |= 1 << uint(lane)
			}
			if visible != 0 {
				shade.quad_batch_add(
					&batch,
					{
						samples = samples,
						derivatives = derivatives,
						visible = visible,
						x = x,
						y = y,
					},
				)
			}
		}
	}

	shade.quad_batch_flush(&batch)
	colors: [QUADS]vmath.Vec3
	seen: [QUADS]vmath.Vec3 // roughly as the display shows them
	for &color, index in colors {
		if slots[index] < 0 {
			continue
		}

		color = {coarse[index * 3], coarse[index * 3 + 1], coarse[index * 3 + 2]}
		for c in 0 ..< 3 {
			value := max(color[c], 0)
			seen[index][c] = math.sqrt(value / (1 + value))
		}
	}

	smooth: [QUADS]bool
	for &flat, index in smooth {
		x, y := index % TILE_QUADS, index / TILE_QUADS
		flat = candidate[index]
		for ny := y - 1; flat && ny <= y + 1; ny += 1 {
			for nx in x - 1 ..= x + 1 {
				other := ny * TILE_QUADS + nx
				difference := seen[other] - seen[index]
				if max(abs(difference.x), abs(difference.y), abs(difference.z)) > SMOOTH_LIMIT {
					flat = false
					break
				}
			}
		}
	}
	for flat, index in smooth {
		if !flat {
			continue
		}

		x, y := index % TILE_QUADS, index / TILE_QUADS
		color := colors[index]
		for lane in 0 ..< 4 {
			// Each pixel lies a quarter of the way toward the quads on its side.
			nx := x + (lane & 1) * 2 - 1
			ny := y + (lane >> 1) * 2 - 1
			mixed :=
				color * (9.0 / 16) +
				colors[y * TILE_QUADS + nx] * (3.0 / 16) +
				colors[ny * TILE_QUADS + x] * (3.0 / 16) +
				colors[ny * TILE_QUADS + nx] * (1.0 / 16)
			at :=
				((region.min_y + y * 2 + lane >> 1) * fb.width + region.min_x + x * 2 + lane & 1) *
				3
			fb.hdr[at], fb.hdr[at + 1], fb.hdr[at + 2] = mixed.x, mixed.y, mixed.z
		}
		buffer.won[index] = {}
	}
}
