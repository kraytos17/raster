package tiled

import "core:slice"
import "core:sync"
import "src:executor"
import "src:gltf"
import meshes "src:mesh"
import "src:meshprep"
import "src:raster"
import "src:shade"
import shadows "src:shadow"
import "src:vmath"

Depth_Shader :: struct {
	model_view_projection: vmath.Mat4,
}

depth_vertex :: proc(
	shader: ^Depth_Shader,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	world := vmath.Vec4{position.x, position.y, position.z, 1}
	return raster.Clip_Vertex{pos = vmath.mul(shader.model_view_projection, world)}
}

// Rasterizes one prepared triangle's depth into the plane, restricted to
// `region`.
rasterize_shadow_setup :: proc(
	depth: []f32,
	size: int,
	setup: raster.Screen_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	raster.rasterize_triangle_quads(int, setup, size, size, depth, nil, nil, region, hiz)
}

// Rasterizes `mesh` from the light's point of view into `shadow`.
// Chunked prepare culls whole chunks in light space; diagnostics stay nil
// here (scoped to the visible camera pass). Returns false on a clip error.
render_shadow_map :: proc(
	shadow: ^shadows.Map,
	light_view_projection: vmath.Mat4,
	mesh: ^meshes.Mesh,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	chunks: []meshes.Chunk = nil,
	double_sided: bool = false,
) -> bool {
	shader := Depth_Shader {
		model_view_projection = light_view_projection,
	}

	ok := false
	if len(chunks) == 0 {
		ok = meshprep.prepare_mesh(
			Depth_Shader,
			depth_vertex,
			&shader,
			mesh,
			shadows.MAP_SIZE,
			shadows.MAP_SIZE,
			1,
			prepared,
			nil,
			double_sided,
		)
	} else {
		ok = meshprep.prepare_mesh_chunked(
			Depth_Shader,
			depth_vertex,
			&shader,
			mesh,
			shadows.MAP_SIZE,
			shadows.MAP_SIZE,
			1,
			light_view_projection,
			chunks,
			prepared,
			nil,
			double_sided,
		)
	}
	if !ok {
		return false
	}

	shadows.clear_map(shadow)
	for &triangle in prepared {
		rasterize_shadow_setup(shadow.depth, shadows.MAP_SIZE, triangle.setup)
	}
	return true
}

// Depth-only shadow pass over tiles: parallel prepare into per-worker
// scratch, CSR binning, then one worker per shadow-map tile rasterizing
// depth with a no-op fragment.
@(private)
shadow_pass :: proc(
	depth: []f32,
	size: int,
	light_view_projection: vmath.Mat4,
	casters: []Shadow_Caster,
	state: ^State,
) -> bool {
	clear(&state.work_ranges)
	stats: shade.Stats_Local
	total := 0
	has_cutout := false
	for caster, i in casters {
		if caster.cutout.cutoff > 0 {
			has_cutout = true
			continue
		}
		total += append_work_ranges(
			&state.work_ranges,
			{mesh = caster.mesh, draw = u32(i), double_sided = caster.double_sided},
			caster.chunks,
			light_view_projection,
			&stats,
		)
	}

	tiles := (size + RASTER_TILE_SIZE - 1) / RASTER_TILE_SIZE
	shares := prepare_shares(executor.concurrency(&state.executor), total, tiles * tiles)
	reserve_prepared(&state.thread_shadow_prepared, shares, total)
	failed := 0
	prepare_ctx := Tiled_Depth_Prepare_Ctx {
		ranges      = state.work_ranges[:],
		total       = total,
		mvp         = light_view_projection,
		size        = size,
		share_count = shares,
		out         = &state.thread_shadow_prepared,
		failed      = &failed,
	}
	executor.execute(
		Tiled_Depth_Prepare_Ctx,
		&state.executor,
		shares,
		&prepare_ctx,
		tiled_depth_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}

	bin_triangles(&state.bins, state.thread_shadow_prepared[:shares], size, size, &state.executor)
	shadow_ctx := Tiled_Shadow_Ctx {
		depth = depth,
		size  = size,
		state = state,
	}
	executor.execute(
		Tiled_Shadow_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&shadow_ctx,
		tiled_shadow_worker,
	)
	if has_cutout {
		return cutout_pass(depth, size, light_view_projection, casters, state)
	}
	return true
}

// Adds the casters with holes to the finished depth plane. They need their uvs,
// so they go through the full vertex stage.
@(private = "file")
cutout_pass :: proc(
	depth: []f32,
	size: int,
	light_view_projection: vmath.Mat4,
	casters: []Shadow_Caster,
	state: ^State,
) -> bool {
	state.cutout_shader = {
		model_view_projection = light_view_projection,
	}

	clear(&state.work_ranges)
	stats: shade.Stats_Local
	total := 0
	for caster, i in casters {
		if caster.cutout.cutoff > 0 {
			total += append_work_ranges(
				&state.work_ranges,
				{mesh = caster.mesh, draw = u32(i), double_sided = caster.double_sided},
				caster.chunks,
				light_view_projection,
				&stats,
			)
		}
	}

	shares := executor.concurrency(&state.executor)
	reserve_prepared(&state.thread_prepared, shares, total)
	failed := 0
	prepare_ctx := Cutout_Prepare_Ctx {
		shader      = &state.cutout_shader,
		ranges      = state.work_ranges[:],
		total       = total,
		size        = size,
		share_count = shares,
		out         = &state.thread_prepared,
		failed      = &failed,
	}
	executor.execute(
		Cutout_Prepare_Ctx,
		&state.executor,
		shares,
		&prepare_ctx,
		cutout_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}

	bin_triangles(&state.bins, state.thread_prepared[:shares], size, size, &state.executor)
	cutout_ctx := Tiled_Cutout_Ctx {
		depth   = depth,
		size    = size,
		casters = casters,
		state   = state,
	}
	executor.execute(
		Tiled_Cutout_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&cutout_ctx,
		tiled_cutout_worker,
	)
	return true
}

@(private = "file")
cutout_vertex :: proc(
	shader: ^Depth_Shader,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	out := depth_vertex(shader, position, uv, normal, tangent)
	shade.put_vec2(&out.attrs, shade.ATTR_UV, uv)
	return out
}

Cutout_Prepare_Ctx :: struct {
	shader:      ^Depth_Shader,
	ranges:      []Work_Range,
	total:       int, // triangles across all ranges
	size:        int, // of the square map
	share_count: int,
	out:         ^[dynamic][dynamic]shade.Prepared_Triangle,
	failed:      ^int, // atomic flag
}

// Prepares one share of the cutout casters, in list order, so the concatenated
// output stays in (draw, triangle) order.
@(private = "file")
cutout_prepare_worker :: proc(c: ^Cutout_Prepare_Ctx, share: int) {
	begin, end := executor.partition_range(c.total, c.share_count, share)
	prepared := &c.out[share]
	local: shade.Stats_Local
	offset := 0
	for range in c.ranges {
		if offset >= end {
			return
		}

		low, high := max(begin, offset), min(end, offset + range.count)
		if low < high {
			first := range.first_triangle + low - offset
			appended := len(prepared)
			if !meshprep.prepare_mesh_range_tracked(
				Depth_Shader,
				cutout_vertex,
				c.shader,
				range.mesh,
				c.size,
				c.size,
				1,
				first,
				first + high - low,
				prepared,
				&local,
				false,
				range.double_sided,
			) {
				log_failed_range(.Render, range.draw, first, high - low)
				sync.atomic_store(c.failed, 1)
				return
			}
			for &triangle in prepared[appended:] {
				triangle.draw = range.draw
			}
		}
		offset += range.count
	}
}

@(private = "file")
Tiled_Cutout_Ctx :: struct {
	depth:   []f32,
	size:    int,
	casters: []Shadow_Caster,
	state:   ^State,
}

@(private = "file")
tiled_cutout_worker :: proc(ctx: ^Tiled_Cutout_Ctx, tile: int) {
	bins := &ctx.state.bins
	region := tile_region(bins.columns, tile, ctx.size, ctx.size)
	for packed in tile_bin_indices(bins, tile) {
		tri := binned_triangle(ctx.state.thread_prepared, packed)
		shade.rasterize_cutout(ctx.depth, ctx.size, tri, &ctx.casters[tri.draw].cutout, region)
	}
}

shadow_map :: proc(
	shadow: ^shadows.Map,
	light_view_projection: vmath.Mat4,
	mesh: ^meshes.Mesh,
	state: ^State,
	chunks: []meshes.Chunk = nil,
	double_sided: bool = false,
) -> bool {
	casters := [1]Shadow_Caster{{mesh = mesh, double_sided = double_sided, chunks = chunks}}
	state.active = &state.shadow_map
	return shadow_pass(shadow.depth, shadows.MAP_SIZE, light_view_projection, casters[:], state)
}

// Renders every caster's depth into the state's shadow map in one pass.
shadow_map_draws :: proc(
	state: ^State,
	light_view_projection: vmath.Mat4,
	casters: []Shadow_Caster,
) -> bool {
	state.active = &state.shadow_map
	return shadow_pass(
		state.shadow_map.depth,
		shadows.MAP_SIZE,
		light_view_projection,
		casters,
		state,
	)
}


// Blended surfaces cast a shadow where they are at least this opaque.
@(private = "file")
BLEND_SHADOW_CUTOFF :: 0.5

// The casters of the submeshes `variant_index` draws, in temporary storage.
submesh_casters :: proc(
	submeshes: ^[dynamic]gltf.Submesh,
	variant_index := -1,
) -> []Shadow_Caster {
	casters := make([dynamic]Shadow_Caster, 0, len(submeshes^), context.temp_allocator)
	for &sub in submeshes {
		material := gltf.variant_material(&sub, variant_index) or_continue
		factors := &material.factors
		caster := Shadow_Caster {
			mesh         = &sub.mesh,
			double_sided = factors.double_sided,
		}

		cutoff: f32
		switch factors.alpha_mode {
		case .Opaque:
		case .Mask:
			cutoff = factors.alpha_cutoff
		case .Blend:
			cutoff = BLEND_SHADOW_CUTOFF
		}
		if cutoff > 0 && .Base_Color in material.present {
			caster.cutout = shade.cutout_of(factors, &material.textures[.Base_Color], cutoff)
		} else if factors.alpha < cutoff {
			continue // nowhere solid
		}
		append(&casters, caster)
	}
	return casters[:]
}

Tiled_Shadow_Ctx :: struct {
	depth: []f32,
	size:  int,
	state: ^State,
}

@(private = "file")
tiled_shadow_worker :: proc(ctx: ^Tiled_Shadow_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	region := tile_region(bins.columns, tile, c.size, c.size)
	for y in region.min_y ..< region.max_y {
		slice.fill(c.depth[y * c.size + region.min_x:y * c.size + region.max_x], 0)
	}
	for packed in tile_bin_indices(bins, tile) {
		tri := binned_triangle(c.state.thread_shadow_prepared, packed)
		rasterize_shadow_setup(c.depth, c.size, shade.shadow_setup(tri), region)
	}
}
