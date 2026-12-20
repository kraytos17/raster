package render

import simd "core:simd"
import "core:slice"
import "src:memory"
import "src:raster"
import "src:vmath"

// Tile-local G-buffers for deferred shading. Geometry pass fills covered
// pixels with interpolated attributes (depth plane and Hi-Z are updated
// exactly as in forward shading); the shade pass then runs the existing
// store kernels over covered quads. Output is bit-identical to forward.

// Diffuse sample without tangent: the diffuse store never reads tangent
// (only PBR normal perturbation does), so the deferred diffuse G-buffer
// skips interpolating and storing it.
Deferred_Diffuse_Sample :: struct {
	uv:     vmath.Vec2f,
	normal: vmath.Vec3f,
	light:  vmath.Vec4f,
	color:  vmath.Vec4f,
	uv1:    vmath.Vec2f,
}

@(private = "file")
floor_interpolate_deferred_diffuse_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Deferred_Diffuse_Sample {
	w0 := simd.f32x4{lanes[0].a0, lanes[1].a0, lanes[2].a0, lanes[3].a0}
	w1 := simd.f32x4{lanes[0].a1, lanes[1].a1, lanes[2].a1, lanes[3].a1}
	w2 := simd.f32x4{lanes[0].a2, lanes[1].a2, lanes[2].a2, lanes[3].a2}
	lerp4 :: proc(ac, bc, cc: f32, w0, w1, w2: simd.f32x4) -> [4]f32 {
		return transmute([4]f32)(simd.f32x4(ac) * w0 + simd.f32x4(bc) * w1 + simd.f32x4(cc) * w2)
	}

	uvx := lerp4(a.attrs[ATTR_UV], b.attrs[ATTR_UV], c.attrs[ATTR_UV], w0, w1, w2)
	uvy := lerp4(a.attrs[ATTR_UV + 1], b.attrs[ATTR_UV + 1], c.attrs[ATTR_UV + 1], w0, w1, w2)
	u1x := lerp4(a.attrs[ATTR_UV1], b.attrs[ATTR_UV1], c.attrs[ATTR_UV1], w0, w1, w2)
	u1y := lerp4(a.attrs[ATTR_UV1 + 1], b.attrs[ATTR_UV1 + 1], c.attrs[ATTR_UV1 + 1], w0, w1, w2)
	nx := lerp4(a.attrs[ATTR_NORMAL], b.attrs[ATTR_NORMAL], c.attrs[ATTR_NORMAL], w0, w1, w2)
	ny := lerp4(
		a.attrs[ATTR_NORMAL + 1],
		b.attrs[ATTR_NORMAL + 1],
		c.attrs[ATTR_NORMAL + 1],
		w0,
		w1,
		w2,
	)
	nz := lerp4(
		a.attrs[ATTR_NORMAL + 2],
		b.attrs[ATTR_NORMAL + 2],
		c.attrs[ATTR_NORMAL + 2],
		w0,
		w1,
		w2,
	)

	lx := lerp4(a.attrs[ATTR_LIGHT], b.attrs[ATTR_LIGHT], c.attrs[ATTR_LIGHT], w0, w1, w2)
	ly := lerp4(
		a.attrs[ATTR_LIGHT + 1],
		b.attrs[ATTR_LIGHT + 1],
		c.attrs[ATTR_LIGHT + 1],
		w0,
		w1,
		w2,
	)
	lz := lerp4(
		a.attrs[ATTR_LIGHT + 2],
		b.attrs[ATTR_LIGHT + 2],
		c.attrs[ATTR_LIGHT + 2],
		w0,
		w1,
		w2,
	)
	lw := lerp4(
		a.attrs[ATTR_LIGHT + 3],
		b.attrs[ATTR_LIGHT + 3],
		c.attrs[ATTR_LIGHT + 3],
		w0,
		w1,
		w2,
	)

	cr := lerp4(a.attrs[ATTR_COLOR], b.attrs[ATTR_COLOR], c.attrs[ATTR_COLOR], w0, w1, w2)
	cg := lerp4(
		a.attrs[ATTR_COLOR + 1],
		b.attrs[ATTR_COLOR + 1],
		c.attrs[ATTR_COLOR + 1],
		w0,
		w1,
		w2,
	)
	cb := lerp4(
		a.attrs[ATTR_COLOR + 2],
		b.attrs[ATTR_COLOR + 2],
		c.attrs[ATTR_COLOR + 2],
		w0,
		w1,
		w2,
	)
	ca := lerp4(
		a.attrs[ATTR_COLOR + 3],
		b.attrs[ATTR_COLOR + 3],
		c.attrs[ATTR_COLOR + 3],
		w0,
		w1,
		w2,
	)
	if a.attrs[ATTR_COLOR] == b.attrs[ATTR_COLOR] && b.attrs[ATTR_COLOR] == c.attrs[ATTR_COLOR] {
		cr = {a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR]}
	}
	if a.attrs[ATTR_COLOR + 1] == b.attrs[ATTR_COLOR + 1] &&
	   b.attrs[ATTR_COLOR + 1] == c.attrs[ATTR_COLOR + 1] {
		cg = {
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
		}
	}
	if a.attrs[ATTR_COLOR + 2] == b.attrs[ATTR_COLOR + 2] &&
	   b.attrs[ATTR_COLOR + 2] == c.attrs[ATTR_COLOR + 2] {
		cb = {
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
		}
	}
	if a.attrs[ATTR_COLOR + 3] == b.attrs[ATTR_COLOR + 3] &&
	   b.attrs[ATTR_COLOR + 3] == c.attrs[ATTR_COLOR + 3] {
		ca = {
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
		}
	}

	out: [4]Deferred_Diffuse_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			{uvx[lane], uvy[lane]},
			{nx[lane], ny[lane], nz[lane]},
			{lx[lane], ly[lane], lz[lane], lw[lane]},
			{cr[lane], cg[lane], cb[lane], ca[lane]},
			{u1x[lane], u1y[lane]},
		}
	}
	return out
}

Deferred_Diffuse_Buffer :: struct {
	samples:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]Deferred_Diffuse_Sample,
	quad_uvs: [RASTER_TILE_SIZE * RASTER_TILE_SIZE][4]vmath.Vec2f,
	covered:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]bool,
}

Deferred_Pbr_Buffer :: struct {
	samples:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]Pbr_Sample,
	quad_uvs: [RASTER_TILE_SIZE * RASTER_TILE_SIZE][4]vmath.Vec2f,
	covered:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]bool,
}

// Reusable per-thread G-buffer scratch. Only `covered` is reset per tile;
// samples/quad_uvs are overwritten for covered lanes before any read.
@(thread_local)
deferred_diffuse_buffer: Deferred_Diffuse_Buffer

@(thread_local)
deferred_pbr_buffer: Deferred_Pbr_Buffer

deferred_diffuse_reset :: proc(buffer: ^Deferred_Diffuse_Buffer) {
	slice.fill(buffer.covered[:], false)
}

deferred_pbr_reset :: proc(buffer: ^Deferred_Pbr_Buffer) {
	slice.fill(buffer.covered[:], false)
}

@(private = "file")
Deferred_Diffuse_Geometry_Ctx :: struct {
	a, b, c:            raster.Clip_Vertex,
	origin_x, origin_y: int,
	buffer:             ^Deferred_Diffuse_Buffer,
}

@(private = "file")
Deferred_Pbr_Geometry_Ctx :: struct {
	a, b, c:            raster.Clip_Vertex,
	origin_x, origin_y: int,
	buffer:             ^Deferred_Pbr_Buffer,
}

@(private = "file")
gbuffer_diffuse_emit :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := (^Deferred_Diffuse_Geometry_Ctx)(user)
	samples := floor_interpolate_deferred_diffuse_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	u: [4]vmath.Vec2f
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		lx := quad_x + (lane & 1) - ctx.origin_x
		ly := quad_y + (lane >> 1) - ctx.origin_y
		if lx < 0 || lx >= RASTER_TILE_SIZE || ly < 0 || ly >= RASTER_TILE_SIZE {
			continue
		}

		index := ly * RASTER_TILE_SIZE + lx
		ctx.buffer.samples[index] = samples[lane]
		ctx.buffer.quad_uvs[index] = u
		ctx.buffer.covered[index] = true
	}
}

@(private = "file")
gbuffer_pbr_emit :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := (^Deferred_Pbr_Geometry_Ctx)(user)
	samples := floor_interpolate_pbr_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	u: [4]vmath.Vec2f
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		lx := quad_x + (lane & 1) - ctx.origin_x
		ly := quad_y + (lane >> 1) - ctx.origin_y
		if lx < 0 || lx >= RASTER_TILE_SIZE || ly < 0 || ly >= RASTER_TILE_SIZE {
			continue
		}

		index := ly * RASTER_TILE_SIZE + lx
		ctx.buffer.samples[index] = samples[lane]
		ctx.buffer.quad_uvs[index] = u
		ctx.buffer.covered[index] = true
	}
}

// Geometry pass for one prepared triangle: same rasterizer, depth plane,
// and Hi-Z updates as forward rasterization; visible lanes scatter their
// interpolated diffuse attributes into the tile G-buffer instead of
// shading immediately.
rasterize_prepared_deferred_diffuse :: proc(
	fb: ^memory.Framebuffer,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region,
	hiz: ^raster.HiZ_Pyramid,
	buffer: ^Deferred_Diffuse_Buffer,
) {
	ctx := Deferred_Diffuse_Geometry_Ctx {
		a        = tri.vertices[0],
		b        = tri.vertices[1],
		c        = tri.vertices[2],
		origin_x = region.min_x,
		origin_y = region.min_y,
		buffer   = buffer,
	}
	raster.rasterize_triangle_quads(
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		gbuffer_diffuse_emit,
		region,
		hiz,
	)
}

rasterize_prepared_deferred_pbr :: proc(
	fb: ^memory.Framebuffer,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region,
	hiz: ^raster.HiZ_Pyramid,
	buffer: ^Deferred_Pbr_Buffer,
) {
	ctx := Deferred_Pbr_Geometry_Ctx {
		a        = tri.vertices[0],
		b        = tri.vertices[1],
		c        = tri.vertices[2],
		origin_x = region.min_x,
		origin_y = region.min_y,
		buffer   = buffer,
	}
	raster.rasterize_triangle_quads(
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		gbuffer_pbr_emit,
		region,
		hiz,
	)
}

// Shade pass: run the forward store kernels over covered quads gathered
// from the G-buffer. Mip LODs must come from the winner triangle's whole
// quad UVs (stored per pixel as quad_uvs), exactly as forward shading
// derives them — gathering per-pixel samples from different winners into
// one quad would change derivatives. Uniform quads batch in one store
// call; mixed quads fall back to per-lane calls with replicated samples
// (store kernels write only visible_mask lanes, so filler lanes are
// discarded after shading, as in forward fallback lanes).
shade_deferred_diffuse_tile :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Diffuse_Buffer,
) {
	for gy in 0 ..< RASTER_TILE_SIZE / 2 {
		for gx in 0 ..< RASTER_TILE_SIZE / 2 {
			mask: u32
			samples: [4]Diffuse_Sample
			lane_uvs: [4][4]vmath.Vec2f
			for lane in 0 ..< 4 {
				lx := gx * 2 + (lane & 1)
				ly := gy * 2 + (lane >> 1)
				index := ly * RASTER_TILE_SIZE + lx
				if buffer.covered[index] {
					mask |= 1 << uint(lane)
					slim := buffer.samples[index]
					samples[lane] = Diffuse_Sample {
						uv      = slim.uv,
						normal  = slim.normal,
						light   = slim.light,
						tangent = {0, 0, 0, 0},
						color   = slim.color,
						uv1     = slim.uv1,
					}
					lane_uvs[lane] = buffer.quad_uvs[index]
				}
			}
			if mask == 0 {
				continue
			}

			quad_x := region.min_x + gx * 2
			quad_y := region.min_y + gy * 2

			group_mask: [4]u32
			group_uvs: [4][4]vmath.Vec2f
			group_first: [4]int
			group_count := 0
			for lane in 0 ..< 4 {
				if mask & (1 << uint(lane)) == 0 {
					continue
				}

				group := -1
				for g in 0 ..< group_count {
					if group_uvs[g] == lane_uvs[lane] {
						group = g
						break
					}
				}
				if group < 0 {
					group = group_count
					group_count += 1
					group_uvs[group] = lane_uvs[lane]
					group_first[group] = lane
				}
				group_mask[group] |= 1 << uint(lane)
			}
			for g in 0 ..< group_count {
				grouped: [4]Diffuse_Sample
				for lane in 0 ..< 4 {
					if group_mask[g] & (1 << uint(lane)) != 0 {
						grouped[lane] = samples[lane]
					} else {
						grouped[lane] = samples[group_first[g]]
					}
				}
				quad := raster.Quad_Barycentrics {
					coverage_mask = group_mask[g],
					visible_mask  = group_mask[g],
				}
				store_diffuse_quad(
					fb.color,
					fb.hdr,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&grouped,
					diffuse_quad_lod(shader, group_uvs[g]),
				)
			}
		}
	}
}

shade_deferred_pbr_tile :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Pbr_Buffer,
) {
	for gy in 0 ..< RASTER_TILE_SIZE / 2 {
		for gx in 0 ..< RASTER_TILE_SIZE / 2 {
			mask: u32
			samples: [4]Pbr_Sample
			lane_uvs: [4][4]vmath.Vec2f
			for lane in 0 ..< 4 {
				lx := gx * 2 + (lane & 1)
				ly := gy * 2 + (lane >> 1)
				index := ly * RASTER_TILE_SIZE + lx
				if buffer.covered[index] {
					mask |= 1 << uint(lane)
					samples[lane] = buffer.samples[index]
					lane_uvs[lane] = buffer.quad_uvs[index]
				}
			}
			if mask == 0 {
				continue
			}

			quad_x := region.min_x + gx * 2
			quad_y := region.min_y + gy * 2

			group_mask: [4]u32
			group_uvs: [4][4]vmath.Vec2f
			group_first: [4]int
			group_count := 0
			for lane in 0 ..< 4 {
				if mask & (1 << uint(lane)) == 0 {
					continue
				}

				group := -1
				for g in 0 ..< group_count {
					if group_uvs[g] == lane_uvs[lane] {
						group = g
						break
					}
				}
				if group < 0 {
					group = group_count
					group_count += 1
					group_uvs[group] = lane_uvs[lane]
					group_first[group] = lane
				}
				group_mask[group] |= 1 << uint(lane)
			}
			for g in 0 ..< group_count {
				grouped: [4]Pbr_Sample
				for lane in 0 ..< 4 {
					if group_mask[g] & (1 << uint(lane)) != 0 {
						grouped[lane] = samples[lane]
					} else {
						grouped[lane] = samples[group_first[g]]
					}
				}
				quad := raster.Quad_Barycentrics {
					coverage_mask = group_mask[g],
					visible_mask  = group_mask[g],
				}

				lod, mr_lod, normal_lod := pbr_quad_lods(shader, group_uvs[g])
				store_pbr_quad(
					fb.color,
					fb.hdr,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&grouped,
					lod,
					mr_lod,
					normal_lod,
				)
			}
		}
	}
}
