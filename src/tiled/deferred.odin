package tiled

// Tile-local visibility for deferred shading. The geometry pass resolves depth
// (depth plane and Hi-Z are updated exactly as in forward shading) and records
// which triangle each pixel shows; the shade pass then interpolates and shades
// only those. Output is bit-identical to forward.

import "core:simd"
import "src:framebuffer"
import meshes "src:mesh"
import "src:raster"
import "src:shade"
import "src:texture"
import "src:vmath"

@(private)
TILE_QUADS :: RASTER_TILE_SIZE / 2

// Up to four triangles visible in one 2x2 quad. Weights are the perspective
// weights at all four pixels, including the ones other triangles won.
@(private = "file")
Deferred_Quad :: struct {
	weights:   [4][3]simd.f32x4,
	triangles: [4]^shade.Pending_Triangle,
	vertices:  [4]^[3]raster.Clip_Vertex, // set by fetch_visible
}

// Where the vertices of pending triangles come from.
Triangle_Source :: struct {
	shaders: []shade.Shader, // by draw
	meshes:  []^meshes.Mesh, // by draw
	clipped: [][dynamic]shade.Prepared_Triangle, // the lists triangles name
}

Deferred_Buffer :: struct {
	// Pixels won by each triangle slot of a quad, one bit per lane. No bits: the
	// slot is free and its Deferred_Quad entry is stale.
	won:         [TILE_QUADS * TILE_QUADS][4]u8,
	owners:      [TILE_QUADS * TILE_QUADS][4]u8, // the draw of each slot, in `draws`
	quads:       [TILE_QUADS * TILE_QUADS]Deferred_Quad,
	draws:       [TILE_DRAWS]u32,
	draw_count:  int,
	vertices:    [TILE_TRIANGLES][3]raster.Clip_Vertex, // of the visible triangles
	fetch_count: int, // how many of them there are
	fetched:     [TILE_TRIANGLES]^shade.Pending_Triangle, // whose they are
	buckets:     [FETCH_BUCKETS]u16, // one more than an index into `fetched`, by hash
}

// Each pixel shows one triangle at most.
@(private = "file")
TILE_TRIANGLES :: RASTER_TILE_SIZE * RASTER_TILE_SIZE

@(private = "file")
FETCH_BUCKETS :: 2 * TILE_TRIANGLES

// Draws the buffer can tell apart before it has to be shaded.
@(private = "file")
TILE_DRAWS :: 32

// Reusable per-thread scratch. Only `won` and the counts are reset per tile.
@(thread_local)
deferred_buffer: Deferred_Buffer

@(private = "file")
Deferred_Geometry_Ctx :: struct {
	triangle:           ^shade.Pending_Triangle,
	origin_x, origin_y: int,
	owner:              u8,
	buffer:             ^Deferred_Buffer,
	// For cut-outs only, whose pixels show once their alpha is known.
	fb:                 ^framebuffer.Framebuffer,
	source:             ^Triangle_Source,
	z_ndc:              [3]f32,
	cutout:             shade.Cutout,
	vertices:           [3]raster.Clip_Vertex, // set with `fetched`
	fetched:            bool,
}

@(private = "file")
record_cutout_quad :: proc(
	ctx: ^Deferred_Geometry_Ctx,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	// Many are hidden altogether and never get here.
	if !ctx.fetched {
		fetch_triangle(ctx.source, ctx.triangle, &ctx.vertices)
		ctx.fetched = true
	}

	quad.visible_mask = shade.cutout_solid(&ctx.cutout, &ctx.vertices, quad)
	if quad.visible_mask == 0 {
		return
	}

	fb := ctx.fb
	shade.store_quad_depth(fb.depth, fb.width, quad_x, quad_y, quad.visible_mask, quad, &ctx.z_ndc)
	record_quad(ctx, quad_x, quad_y, quad)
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
	entry.triangles[free] = ctx.triangle
}

deferred_buffer_reset :: proc(buffer: ^Deferred_Buffer) {
	buffer.won = {}
	buffer.draw_count = 0
	buffer.fetch_count = 0
}

// Whether a triangle of `draw` has to wait until the buffer has been shaded.
deferred_buffer_full :: proc(buffer: ^Deferred_Buffer, draw: u32) -> bool {
	return buffer.draw_count == TILE_DRAWS && buffer.draws[TILE_DRAWS - 1] != draw
}

// Geometry pass for one prepared triangle. The buffer keeps pointers into
// `tri` until the tile is shaded.
rasterize_prepared_deferred :: proc(
	fb: ^framebuffer.Framebuffer,
	source: ^Triangle_Source,
	tri: ^shade.Pending_Triangle,
	region: raster.Raster_Region,
	hiz: ^raster.HiZ_Pyramid,
	buffer: ^Deferred_Buffer,
) {
	if buffer.draw_count == 0 || buffer.draws[buffer.draw_count - 1] != tri.draw {
		buffer.draws[buffer.draw_count] = tri.draw
		buffer.draw_count += 1
	}

	ctx: Deferred_Geometry_Ctx = ---
	ctx.triangle, ctx.buffer = tri, buffer
	ctx.origin_x, ctx.origin_y = region.min_x, region.min_y
	ctx.owner = u8(buffer.draw_count - 1)
	setup := pending_setup(source, tri)
	shader := &source.shaders[tri.draw]
	if shader.material.alpha_mode == .Mask {
		material := &shader.material
		ctx.fb, ctx.source, ctx.fetched = fb, source, false
		ctx.z_ndc = setup.z_ndc
		ctx.cutout = {
			texture   = shader.texture,
			texcoord  = material.base_texcoord,
			transform = material.base_transform,
			alpha     = material.alpha,
			cutoff    = vmath.saturate(material.alpha_cutoff),
		}
		raster.rasterize_triangle_quads(
			Deferred_Geometry_Ctx,
			setup,
			fb.width,
			fb.height,
			fb.depth,
			&ctx,
			record_cutout_quad,
			region,
			hiz,
			false,
		)
		return
	}
	raster.rasterize_triangle_quads(
		Deferred_Geometry_Ctx,
		setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		record_quad,
		region,
		hiz,
	)
}

// The setup of one triangle.
pending_setup :: proc(
	source: ^Triangle_Source,
	tri: ^shade.Pending_Triangle,
) -> raster.Screen_Triangle {
	if tri.list >= 0 {
		return source.clipped[tri.list][tri.source].setup
	}
	// Only front-facing triangles get this far.
	setup, _ := raster.make_screen_triangle_fixed(tri.corners, tri.inverse_w, tri.z)
	return setup
}

// The vertices of one triangle.
fetch_triangle :: proc(
	source: ^Triangle_Source,
	tri: ^shade.Pending_Triangle,
	vertices: ^[3]raster.Clip_Vertex,
) {
	if tri.list >= 0 {
		vertices^ = source.clipped[tri.list][tri.source].vertices
	} else {
		shade.fetch_vertices(vertices, &source.shaders[tri.draw], source.meshes[tri.draw], tri)
	}
}

// Fetches the vertices of the triangles that stayed visible in `quads`, each once,
// and points the quads to them.
@(private)
fetch_visible :: proc(
	source: ^Triangle_Source,
	buffer: ^Deferred_Buffer,
	quads: Quad_Set = ~Quad_Set{},
) {
	if buffer.draw_count == 0 {
		return
	}
	if buffer.fetch_count == 0 {
		buffer.buckets = {}
	}

	count := buffer.fetch_count
	defer buffer.fetch_count = count
	for index in quads {
		won := buffer.won[index]
		if won == {} {
			continue
		}

		entry := &buffer.quads[index]
		for pixels, slot in won {
			if pixels == 0 {
				continue
			}

			tri := entry.triangles[slot]
			bucket := int(u64(uintptr(tri)) * 0x9E3779B97F4A7C15 >> 55)
			for buffer.buckets[bucket] != 0 && buffer.fetched[buffer.buckets[bucket] - 1] != tri {
				bucket = (bucket + 1) % FETCH_BUCKETS
			}
			if buffer.buckets[bucket] == 0 {
				fetch_triangle(source, tri, &buffer.vertices[count])
				buffer.fetched[count] = tri
				count += 1
				buffer.buckets[bucket] = u16(count)
			}
			entry.vertices[slot] = &buffer.vertices[buffer.buckets[bucket] - 1]
		}
	}
}

// The quads of a tile that show a draw, and those that show nothing else.
@(private = "file")
Draw_Share :: struct {
	seen, whole: Quad_Set,
}

@(private = "file")
find_shares :: proc(buffer: ^Deferred_Buffer, shares: ^[TILE_DRAWS]Draw_Share) {
	for won, index in buffer.won {
		if won == {} {
			continue
		}

		owners := &buffer.owners[index]
		for pixels, slot in won {
			if pixels == 0 {
				continue
			}

			covered := pixels
			for others in slot + 1 ..< len(won) {
				if owners[others] == owners[slot] {
					covered |= won[others]
				}
			}

			share := &shares[owners[slot]]
			share.seen += {index}
			if covered == 0xF {
				share.whole += {index}
			}
		}
	}
}

// The quads whose four pixels all show some draw.
@(private = "file")
covered_quads :: proc(buffer: ^Deferred_Buffer) -> (covered: Quad_Set) {
	for won, index in buffer.won {
		if won[0] | won[1] | won[2] | won[3] == 0xF {
			covered += {index}
		}
	}
	return covered
}

// Shades the quads that are always shaded and takes what it can of the others from
// the last frame. Returns the quads that are done; none if the tile was not in sight.
@(private = "file")
reuse_quads :: proc(
	fb: ^framebuffer.Framebuffer,
	source: ^Triangle_Source,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	shares: ^[TILE_DRAWS]Draw_Share,
	reuse: ^Reuse,
) -> Quad_Set {
	colors: Quad_Colors = ---
	covered := covered_quads(buffer)
	seen, _ := look_up(reuse, fb, region, covered & reuse.fresh, &colors)
	if seen == {} {
		return {}
	}

	fetch_visible(source, buffer, reuse.fresh)
	for draw, owner in buffer.draws[:buffer.draw_count] {
		shader := &source.shaders[draw]
		quads := shares[owner].seen & reuse.fresh
		shade_deferred_draw(fb, shader, u8(owner), region, buffer, shading, quads)
	}

	same := unchanged(reuse, fb, region, seen, &colors)
	wanted := (blocks_of(same) - reuse.fresh) & covered
	_, taken := look_up(reuse, fb, region, wanted, &colors)
	store_quads(fb, region, taken, &colors)
	return reuse.fresh + taken
}

// Shades the recorded pixels, each once and with its own draw, and empties the
// buffer. A `coarse_contrast` above 0 lets smooth quads of an HDR frame be shaded
// at one pixel in four, where nothing can be taken from the last frame with `reuse`.
shade_deferred_tile :: proc(
	fb: ^framebuffer.Framebuffer,
	source: ^Triangle_Source,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	coarse_contrast: f32 = 0,
	reuse: ^Reuse = nil,
) {
	if buffer.draw_count == 0 {
		return
	}

	shares: [TILE_DRAWS]Draw_Share
	find_shares(buffer, &shares)
	done: Quad_Set
	if reuse != nil && len(reuse.old) > 0 {
		done = reuse_quads(fb, source, region, buffer, shading, &shares, reuse)
	}

	fetch_visible(source, buffer, ~done)
	for draw, owner in buffer.draws[:buffer.draw_count] {
		share := &shares[owner]
		if share.seen == {} {
			continue
		}

		shader := &source.shaders[draw]
		filled: Quad_Set
		if coarse_contrast > 0 && fb.hdr != nil && done == {} {
			filled = shade_coarse_quads(
				fb,
				shader,
				u8(owner),
				region.min_x,
				region.min_y,
				buffer,
				share.whole,
				shading,
				coarse_contrast,
			)
		}

		quads := share.seen - filled - done
		shade_deferred_draw(fb, shader, u8(owner), region, buffer, shading, quads)
	}
	deferred_buffer_reset(buffer)
}

// Shades the pixels of one draw in `quads`, a quad at a time however many triangles
// share it. Mip LODs come from the uvs of a triangle's whole quad, as in forward
// shading, so each triangle's derivatives go along.
@(private = "file")
shade_deferred_draw :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^shade.Shader,
	owner: u8,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
	shading: shade.Shading,
	quads: Quad_Set,
) {
	if quads == {} {
		return
	}

	batch: shade.Quad_Batch = ---
	shade.quad_batch_init(&batch, fb, shader, shading, true)
	for index in quads {
		won := buffer.won[index]
		for &pixels, slot in won {
			if buffer.owners[index][slot] != owner {
				pixels = 0
			}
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
