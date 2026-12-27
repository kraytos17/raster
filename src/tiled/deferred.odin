package tiled

// Tile-local visibility for deferred shading. The geometry pass resolves depth
// (depth plane and Hi-Z are updated exactly as in forward shading) and records
// which triangle each pixel shows; the shade pass then interpolates and shades
// only those. Output is bit-identical to forward.

import "core:simd"
import "src:framebuffer"
import "src:raster"
import "src:shade"
import "src:texture"

@(private)
TILE_QUADS :: RASTER_TILE_SIZE / 2

// Up to four triangles visible in one 2x2 quad. Weights are the perspective
// weights at all four pixels, including the ones other triangles won.
@(private = "file")
Deferred_Quad :: struct {
	weights:  [4][3]simd.f32x4,
	vertices: [4]^[3]raster.Clip_Vertex,
}

Deferred_Buffer :: struct {
	// Pixels won by each triangle slot of a quad, one bit per lane. No bits: the
	// slot is free and its Deferred_Quad entry is stale.
	won:        [TILE_QUADS * TILE_QUADS][4]u8,
	owners:     [TILE_QUADS * TILE_QUADS][4]u8, // the draw of each slot, in `draws`
	quads:      [TILE_QUADS * TILE_QUADS]Deferred_Quad,
	draws:      [TILE_DRAWS]u32,
	draw_count: int,
}

// Draws the buffer can tell apart before it has to be shaded.
@(private = "file")
TILE_DRAWS :: 32

// Reusable per-thread scratch. Only `won` and `draw_count` are reset per tile.
@(thread_local)
deferred_buffer: Deferred_Buffer

@(private = "file")
Deferred_Geometry_Ctx :: struct {
	vertices:           ^[3]raster.Clip_Vertex,
	origin_x, origin_y: int,
	owner:              u8,
	buffer:             ^Deferred_Buffer,
}

@(private = "file")
record_quad :: proc(
	ctx: ^Deferred_Geometry_Ctx,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	index := (quad_y - ctx.origin_y) / 2 * TILE_QUADS + (quad_x - ctx.origin_x) / 2
	// At most three pixels stay with earlier triangles, so a slot is free.
	won := &ctx.buffer.won[index]
	free := 0
	for &pixels, slot in won {
		pixels &~= u8(quad.visible_mask)
		if pixels == 0 {
			free = slot
		}
	}

	won[free] = u8(quad.visible_mask)
	ctx.buffer.owners[index][free] = ctx.owner
	entry := &ctx.buffer.quads[index]
	entry.weights[free] = quad.a
	entry.vertices[free] = ctx.vertices
}

deferred_buffer_reset :: proc(buffer: ^Deferred_Buffer) {
	buffer.won = {}
	buffer.draw_count = 0
}

// Whether a triangle of `draw` has to wait until the buffer has been shaded.
deferred_buffer_full :: proc(buffer: ^Deferred_Buffer, draw: u32) -> bool {
	return buffer.draw_count == TILE_DRAWS && buffer.draws[TILE_DRAWS - 1] != draw
}

// Geometry pass for one prepared triangle. The buffer keeps pointers into
// `tri` until the tile is shaded.
rasterize_prepared_deferred :: proc(
	fb: ^framebuffer.Framebuffer,
	tri: ^shade.Prepared_Triangle,
	region: raster.Raster_Region,
	hiz: ^raster.HiZ_Pyramid,
	buffer: ^Deferred_Buffer,
) {
	if buffer.draw_count == 0 || buffer.draws[buffer.draw_count - 1] != tri.draw {
		buffer.draws[buffer.draw_count] = tri.draw
		buffer.draw_count += 1
	}

	ctx := Deferred_Geometry_Ctx {
		vertices = &tri.vertices,
		origin_x = region.min_x,
		origin_y = region.min_y,
		owner    = u8(buffer.draw_count - 1),
		buffer   = buffer,
	}
	raster.rasterize_triangle_quads(
		Deferred_Geometry_Ctx,
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		record_quad,
		region,
		hiz,
	)
}

// Shades the recorded pixels, each once and with its own draw, and empties the
// buffer. A `coarse_contrast` above 0 lets smooth quads of an HDR frame be shaded
// at one pixel in four.
shade_deferred_tile :: proc(
	fb: ^framebuffer.Framebuffer,
	shaders: []shade.Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	coarse_contrast: f32 = 0,
) {
	for draw, owner in buffer.draws[:buffer.draw_count] {
		shader := &shaders[draw]
		filled: Quad_Set
		if coarse_contrast > 0 && fb.hdr != nil {
			filled = shade_coarse_quads(
				fb,
				shader,
				u8(owner),
				region.min_x,
				region.min_y,
				buffer,
				shading,
				coarse_contrast,
			)
		}
		shade_deferred_draw(fb, shader, u8(owner), region, buffer, shading, filled)
	}
	deferred_buffer_reset(buffer)
}

// Shades the pixels of one draw outside the `filled` quads, a quad at a time however many triangles share
// it. Mip LODs come from the uvs of a triangle's whole quad, as in forward
// shading, so each triangle's derivatives go along.
@(private = "file")
shade_deferred_draw :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^shade.Shader,
	owner: u8,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	filled: Quad_Set,
) {
	batch: shade.Quad_Batch = ---
	shade.quad_batch_init(&batch, fb, shader, shading)
	for recorded, index in buffer.won {
		if recorded == {} || index in filled {
			continue
		}

		won := recorded
		for &pixels, slot in won {
			if buffer.owners[index][slot] != owner {
				pixels = 0
			}
		}
		if won == {} {
			continue
		}

		entry := &buffer.quads[index]
		samples, mixed := shade.quad_batch_room(&batch)
		added: shade.Quad_Samples = ---
		quad := shade.Shading_Quad {
			samples = samples,
			x       = region.min_x + index % TILE_QUADS * 2,
			y       = region.min_y + index / TILE_QUADS * 2,
		}

		triangles := 0
		for pixels, slot in won {
			if pixels == 0 {
				continue
			}

			// The first triangle fills the whole quad, later ones replace their
			// pixels. Lanes nobody won are shaded along but never stored.
			target := samples if triangles == 0 else &added
			shade.interpolate_quad(target, entry.vertices[slot], entry.weights[slot])
			set0 := texture.quad_derivatives(target.uv)
			derivatives := [2]texture.Quad_Derivatives{set0, set0}
			if batch.uses_uv1 {
				derivatives[1] = texture.quad_derivatives(target.uv1)
			}
			if triangles == 0 {
				quad.derivatives = derivatives
			} else {
				bits := simd.u32x4(u32(pixels)) & simd.u32x4{1, 2, 4, 8}
				merge_samples(samples, &added, simd.lanes_ne(bits, simd.u32x4(0)))
				if quad.mixed == nil && derivatives != quad.derivatives {
					quad.mixed = mixed
					for &set, i in mixed {
						set = {
							sets = {0 = quad.derivatives[i]},
							count = 1,
						}
					}
				}
				if quad.mixed != nil {
					for &set, i in mixed {
						set.sets[set.count] = derivatives[i]
						for &of, lane in set.of {
							if pixels & (1 << uint(lane)) != 0 {
								of = set.count
							}
						}
						set.count += 1
					}
				}
			}

			quad.visible |= u32(pixels)
			triangles += 1
		}
		shade.quad_batch_add(&batch, quad)
	}
	shade.quad_batch_flush(&batch)
}

// Takes the pixels of `from` where `mask` is set.
@(private = "file")
merge_samples :: #force_inline proc(to, from: ^shade.Quad_Samples, mask: simd.u32x4) {
	Lanes :: [shade.QUAD_SAMPLE_COUNT]simd.f32x4
	to_lanes, from_lanes := (^Lanes)(to), (^Lanes)(from)
	#unroll for i in 0 ..< shade.QUAD_SAMPLE_COUNT {
		to_lanes[i] = simd.select(mask, from_lanes[i], to_lanes[i])
	}
}
