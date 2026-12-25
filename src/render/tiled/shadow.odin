package tiled

import "core:slice"
import "core:sync"
import "src:assets"
import "src:assets/gltf"
import "src:raster"
import "src:render/floor"
import "src:render/meshprep"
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
shadow_map :: proc(
	shadow: ^floor.Shadow_Map,
	light_view_projection: vmath.Mat4,
	mesh: ^assets.Mesh,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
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
			floor.SHADOW_MAP_SIZE,
			floor.SHADOW_MAP_SIZE,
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
			floor.SHADOW_MAP_SIZE,
			floor.SHADOW_MAP_SIZE,
			1,
			light_view_projection,
			chunks,
			lod,
			prepared,
			nil,
			double_sided,
		)
	}
	if !ok {
		return false
	}

	floor.shadow_map_clear(shadow)
	for &triangle in prepared {
		rasterize_shadow_setup(shadow.depth, floor.SHADOW_MAP_SIZE, triangle.setup)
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
	state: ^Tile_Render_State,
	clear_map: bool,
) -> bool {
	clear(&state.work_ranges)
	stats: floor.Stats_Local
	total := 0
	for caster, i in casters {
		total += append_work_ranges(
			&state.work_ranges,
			{mesh = caster.mesh, draw = u32(i), double_sided = caster.double_sided},
			caster.chunks,
			light_view_projection,
			&stats,
		)
	}

	worker_count := executor_concurrency(&state.executor)
	reserve_prepared(&state.thread_shadow_prepared, worker_count, total)
	failed := 0
	prepare_ctx := Tiled_Depth_Prepare_Ctx {
		ranges       = state.work_ranges[:],
		total        = total,
		mvp          = light_view_projection,
		size         = size,
		worker_count = worker_count,
		out          = &state.thread_shadow_prepared,
		failed       = &failed,
	}
	executor_execute(
		Tiled_Depth_Prepare_Ctx,
		&state.executor,
		worker_count,
		&prepare_ctx,
		tiled_depth_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}

	bin_triangles(&state.bins, &state.thread_shadow_prepared, size, size, &state.executor)
	shadow_ctx := Tiled_Shadow_Ctx {
		depth = depth,
		size  = size,
		clear = clear_map,
		state = state,
	}
	executor_execute(
		Tiled_Shadow_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&shadow_ctx,
		tiled_shadow_worker,
	)
	return true
}

shadow_map_tiled :: proc(
	shadow: ^floor.Shadow_Map,
	light_view_projection: vmath.Mat4,
	mesh: ^assets.Mesh,
	state: ^Tile_Render_State,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
	clear_map := true,
	double_sided: bool = false,
) -> bool {
	casters := [1]Shadow_Caster{{mesh, double_sided, chunks}}
	state.use_soft_shadow = false
	return shadow_pass(
		shadow.depth,
		floor.SHADOW_MAP_SIZE,
		light_view_projection,
		casters[:],
		state,
		clear_map,
	)
}

// Renders every caster's depth into the state's shadow map in one pass.
shadow_map_tiled_draws :: proc(
	state: ^Tile_Render_State,
	light_view_projection: vmath.Mat4,
	casters: []Shadow_Caster,
) -> bool {
	state.use_soft_shadow = false
	return shadow_pass(
		state.shadow_map.depth,
		floor.SHADOW_MAP_SIZE,
		light_view_projection,
		casters,
		state,
		true,
	)
}

// Renders every submesh's depth into the shared shadow map, so parts shadow
// each other correctly.
shadow_map_tiled_multi :: proc(
	state: ^Tile_Render_State,
	light_view_projection: vmath.Mat4,
	submeshes: ^[dynamic]gltf.Submesh,
) -> bool {
	return shadow_map_tiled_draws(state, light_view_projection, submesh_casters(submeshes))
}

// One caster per submesh, in temporary storage.
submesh_casters :: proc(submeshes: ^[dynamic]gltf.Submesh) -> []Shadow_Caster {
	casters := make([]Shadow_Caster, len(submeshes^), context.temp_allocator)
	for &caster, i in casters {
		caster = {
			mesh         = &submeshes^[i].mesh,
			double_sided = submeshes^[i].material.factors.double_sided,
		}
	}
	return casters
}

Tiled_Shadow_Ctx :: struct {
	depth: []f32,
	size:  int,
	clear: bool,
	state: ^Tile_Render_State,
}

@(private = "file")
tiled_shadow_worker :: proc(ctx: ^Tiled_Shadow_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	region := tile_region(bins.columns, tile, c.size, c.size)
	if c.clear {
		for y in region.min_y ..< region.max_y {
			slice.fill(c.depth[y * c.size + region.min_x:y * c.size + region.max_x], 0)
		}
	}
	for packed in tile_bin_indices(bins, tile) {
		tri := binned_triangle(c.state.thread_shadow_prepared, packed)
		rasterize_shadow_setup(c.depth, c.size, tri.setup, region)
	}
}
