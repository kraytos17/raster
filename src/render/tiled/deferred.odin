package tiled

import "core:slice"
import "src:memory"
import "src:memory/texture"
import "src:raster"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"

// Tile-local G-buffers for deferred shading. Geometry pass fills covered
// pixels with interpolated attributes (depth plane and Hi-Z are updated
// exactly as in forward shading); the shade pass then runs the existing
// store kernels over covered quads. Output is bit-identical to forward.

// Diffuse sample without tangent: the diffuse store never reads tangent
// (only PBR normal perturbation does), so the deferred diffuse G-buffer
// skips interpolating and storing it.
Deferred_Diffuse_Sample :: struct {
	uv:     vmath.Vec2,
	normal: vmath.Vec3,
	light:  vmath.Vec4,
	color:  vmath.Vec4,
	uv1:    vmath.Vec2,
}

@(private = "file")
floor_interpolate_deferred_diffuse_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Deferred_Diffuse_Sample {
	common := floor.interpolate_quad(a, b, c, lanes, false)
	out: [4]Deferred_Diffuse_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			common[lane].uv,
			common[lane].normal,
			common[lane].light,
			common[lane].color,
			common[lane].uv1,
		}
	}
	return out
}

Deferred_Diffuse_Buffer :: struct {
	samples:  [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE]Deferred_Diffuse_Sample,
	quad_uvs: [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE][4]vmath.Vec2,
	covered:  [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE]bool,
}

Deferred_Pbr_Buffer :: struct {
	samples:  [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE]floor.Pbr_Sample,
	quad_uvs: [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE][4]vmath.Vec2,
	covered:  [tiled.RASTER_TILE_SIZE * tiled.RASTER_TILE_SIZE]bool,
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
gbuffer_diffuse_emit :: proc(
	user: ^Deferred_Diffuse_Geometry_Ctx,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	ctx := user
	samples := floor_interpolate_deferred_diffuse_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	u: [4]vmath.Vec2
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		lx := quad_x + (lane & 1) - ctx.origin_x
		ly := quad_y + (lane >> 1) - ctx.origin_y
		if lx < 0 || lx >= tiled.RASTER_TILE_SIZE || ly < 0 || ly >= tiled.RASTER_TILE_SIZE {
			continue
		}

		index := ly * tiled.RASTER_TILE_SIZE + lx
		ctx.buffer.samples[index] = samples[lane]
		ctx.buffer.quad_uvs[index] = u
		ctx.buffer.covered[index] = true
	}
}

@(private = "file")
gbuffer_pbr_emit :: proc(
	user: ^Deferred_Pbr_Geometry_Ctx,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	ctx := user
	samples := floor.interpolate_pbr_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	u: [4]vmath.Vec2
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		lx := quad_x + (lane & 1) - ctx.origin_x
		ly := quad_y + (lane >> 1) - ctx.origin_y
		if lx < 0 || lx >= tiled.RASTER_TILE_SIZE || ly < 0 || ly >= tiled.RASTER_TILE_SIZE {
			continue
		}

		index := ly * tiled.RASTER_TILE_SIZE + lx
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
	tri: ^floor.Prepared_Triangle,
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
		Deferred_Diffuse_Geometry_Ctx,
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
	tri: ^floor.Prepared_Triangle,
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
		Deferred_Pbr_Geometry_Ctx,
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
	shader: ^floor.Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Diffuse_Buffer,
) {
	for gy in 0 ..< tiled.RASTER_TILE_SIZE / 2 {
		for gx in 0 ..< tiled.RASTER_TILE_SIZE / 2 {
			mask: u32
			samples: [4]floor.Diffuse_Sample
			lane_uvs: [4][4]vmath.Vec2
			for lane in 0 ..< 4 {
				lx := gx * 2 + (lane & 1)
				ly := gy * 2 + (lane >> 1)
				index := ly * tiled.RASTER_TILE_SIZE + lx
				if buffer.covered[index] {
					mask |= 1 << uint(lane)
					slim := buffer.samples[index]
					samples[lane] = floor.Diffuse_Sample {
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
			group_uvs: [4][4]vmath.Vec2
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
				grouped: [4]floor.Diffuse_Sample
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
				floor.store_diffuse_quad(
					fb.color,
					fb.hdr,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&grouped,
					floor.diffuse_quad_lod(shader, group_uvs[g]),
				)
			}
		}
	}
}

shade_deferred_pbr_tile :: proc(
	fb: ^memory.Framebuffer,
	shader: ^floor.Shader,
	region: raster.Raster_Region,
	buffer: ^Deferred_Pbr_Buffer,
) {
	base := floor.pbr_draw_material(shader)
	for gy in 0 ..< tiled.RASTER_TILE_SIZE / 2 {
		for gx in 0 ..< tiled.RASTER_TILE_SIZE / 2 {
			mask: u32
			samples: [4]floor.Pbr_Sample
			lane_uvs: [4][4]vmath.Vec2
			for lane in 0 ..< 4 {
				lx := gx * 2 + (lane & 1)
				ly := gy * 2 + (lane >> 1)
				index := ly * tiled.RASTER_TILE_SIZE + lx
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
			group_uvs: [4][4]vmath.Vec2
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
				grouped: [4]floor.Pbr_Sample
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

				derivatives := texture.quad_derivatives(group_uvs[g])
				floor.store_pbr_quad(
					fb.color,
					fb.hdr,
					fb.width,
					shader,
					&quad,
					quad_x,
					quad_y,
					&grouped,
					derivatives,
					&base,
				)
			}
		}
	}
}
