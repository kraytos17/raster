package render

import "base:intrinsics"
import "src:memory"
import "src:raster"
import "src:vmath"

// Tile-local G-buffers for deferred shading. Geometry pass fills covered
// pixels with interpolated attributes (depth plane and Hi-Z are updated
// exactly as in forward shading); the shade pass then runs the existing
// store kernels over covered quads. Output is bit-identical to forward.

Deferred_Diffuse_Buffer :: struct {
	samples:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]Diffuse_Sample,
	quad_uvs: [RASTER_TILE_SIZE * RASTER_TILE_SIZE][4]vmath.Vec2f,
	covered:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]bool,
}

Deferred_Pbr_Buffer :: struct {
	samples:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]Pbr_Sample,
	quad_uvs: [RASTER_TILE_SIZE * RASTER_TILE_SIZE][4]vmath.Vec2f,
	covered:  [RASTER_TILE_SIZE * RASTER_TILE_SIZE]bool,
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
	samples := floor_interpolate_diffuse_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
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
					samples[lane] = buffer.samples[index]
					lane_uvs[lane] = buffer.quad_uvs[index]
				}
			}
			if mask == 0 {
				continue
			}

			fallback := intrinsics.count_trailing_zeros(mask)
			uniform := true
			for lane in 0 ..< 4 {
				if mask & (1 << uint(lane)) != 0 && lane_uvs[lane] != lane_uvs[fallback] {
					uniform = false
				}
			}

			quad_x := region.min_x + gx * 2
			quad_y := region.min_y + gy * 2
			if uniform {
				for lane in 0 ..< 4 {
					if mask & (1 << uint(lane)) == 0 {
						samples[lane] = samples[fallback]
					}
				}
				quad := raster.Quad_Barycentrics {
					coverage_mask = mask,
					visible_mask  = mask,
				}
				store_diffuse_quad(
					fb.color,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&samples,
					diffuse_quad_lod(shader, lane_uvs[fallback]),
				)
			} else {
				for lane in 0 ..< 4 {
					if mask & (1 << uint(lane)) == 0 {
						continue
					}

					replicated: [4]Diffuse_Sample
					for i in 0 ..< 4 {
						replicated[i] = samples[lane]
					}
					quad := raster.Quad_Barycentrics {
						coverage_mask = 1 << uint(lane),
						visible_mask  = 1 << uint(lane),
					}
					store_diffuse_quad(
						fb.color,
						fb.width,
						shader,
						&quad,
						quad_x,
						quad_y,
						&replicated,
						diffuse_quad_lod(shader, lane_uvs[lane]),
					)
				}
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

			fallback := intrinsics.count_trailing_zeros(mask)
			uniform := true
			for lane in 0 ..< 4 {
				if mask & (1 << uint(lane)) != 0 && lane_uvs[lane] != lane_uvs[fallback] {
					uniform = false
				}
			}

			quad_x := region.min_x + gx * 2
			quad_y := region.min_y + gy * 2
			if uniform {
				for lane in 0 ..< 4 {
					if mask & (1 << uint(lane)) == 0 {
						samples[lane] = samples[fallback]
					}
				}
				quad := raster.Quad_Barycentrics {
					coverage_mask = mask,
					visible_mask  = mask,
				}

				lod, mr_lod, normal_lod := pbr_quad_lods(shader, lane_uvs[fallback])
				store_pbr_quad(
					fb.color,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&samples,
					lod,
					mr_lod,
					normal_lod,
				)
			} else {
				for lane in 0 ..< 4 {
					if mask & (1 << uint(lane)) == 0 {
						continue
					}

					replicated: [4]Pbr_Sample
					for i in 0 ..< 4 {
						replicated[i] = samples[lane]
					}
					quad := raster.Quad_Barycentrics {
						coverage_mask = 1 << uint(lane),
						visible_mask  = 1 << uint(lane),
					}

					lod, mr_lod, normal_lod := pbr_quad_lods(shader, lane_uvs[lane])
					store_pbr_quad(
						fb.color,
						fb.width,
						shader,
						&quad,
						quad_x,
						quad_y,
						&replicated,
						lod,
						mr_lod,
						normal_lod,
					)
				}
			}
		}
	}
}
