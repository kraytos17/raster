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

@(private = "file")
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
// buffer.
shade_deferred_tile :: proc(
	fb: ^framebuffer.Framebuffer,
	shaders: []shade.Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
) {
	for draw, owner in buffer.draws[:buffer.draw_count] {
		shade_deferred_draw(fb, &shaders[draw], u8(owner), region, buffer, shading)
	}

	deferred_buffer_reset(buffer)
}

// Shades the pixels of one draw. Mip LODs come from the uvs of a triangle's
// whole quad, as in forward shading, so pixels are shaded together only where
// those match.
@(private = "file")
shade_deferred_draw :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^shade.Shader,
	owner: u8,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
) {
	batch: shade.Quad_Batch = ---
	shade.quad_batch_init(&batch, fb, shader, shading)
	for recorded, index in buffer.won {
		if recorded == {} {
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
		samples := shade.quad_batch_samples(&batch)
		added: shade.Quad_Samples = ---
		group_uvs: [4][2]simd.f32x4 = ---
		group_uvs1: [4][2]simd.f32x4 = ---
		group_pixels: [4]u32
		group_count := 0
		for pixels, slot in won {
			if pixels == 0 {
				continue
			}

			// The first triangle fills the whole quad, later ones replace their
			// pixels. Lanes nobody won are shaded along but never stored.
			target := samples if group_count == 0 else &added
			shade.interpolate_quad(target, entry.vertices[slot], entry.weights[slot])
			uv, uv1 := target.uv, target.uv1
			if group_count != 0 {
				bits := simd.u32x4(u32(pixels)) & simd.u32x4{1, 2, 4, 8}
				merge_samples(samples, &added, simd.lanes_ne(bits, simd.u32x4(0)))
			}

			group := 0
			for group < group_count &&
			    !(same_uvs(group_uvs[group], uv) &&
					    (!batch.uses_uv1 || same_uvs(group_uvs1[group], uv1))) {
				group += 1
			}
			if group == group_count {
				group_uvs[group] = uv
				group_uvs1[group] = uv1
				group_count += 1
			}
			group_pixels[group] |= u32(pixels)
		}

		quad_x := region.min_x + index % TILE_QUADS * 2
		quad_y := region.min_y + index / TILE_QUADS * 2
		for group in 0 ..< group_count {
			set0 := texture.quad_derivatives(group_uvs[group])
			derivatives := [2]texture.Quad_Derivatives{set0, set0}
			if batch.uses_uv1 {
				derivatives[1] = texture.quad_derivatives(group_uvs1[group])
			}
			shade.quad_batch_add(
				&batch,
				{
					samples = samples,
					derivatives = derivatives,
					visible = group_pixels[group],
					x = quad_x,
					y = quad_y,
				},
			)
		}
	}
	shade.quad_batch_flush(&batch)
}

@(private = "file")
same_uvs :: #force_inline proc(a, b: [2]simd.f32x4) -> bool {
	return simd.reduce_and(simd.lanes_eq(a.x, b.x) & simd.lanes_eq(a.y, b.y)) != 0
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
