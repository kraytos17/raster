package tiled

import "base:runtime"
import "core:sync"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:pbr"
import "src:raster"
import "src:render/camera"
import "src:render/floor"
import "src:render/meshprep"
import "src:vmath"

// Persistent per-worker scratch plus the executor and bins, retained across
// frames so steady-state rendering allocates nothing.
Tile_Render_State :: struct {
	executor:               Tile_Executor,
	bins:                   Tile_Bins,
	thread_prepared:        [dynamic][dynamic]floor.Prepared_Triangle,
	thread_shadow_prepared: [dynamic][dynamic]floor.Prepared_Triangle,
	thread_diagnostics:     [dynamic]floor.Stats_Local,
	shadow_map:             floor.Shadow_Map,
	use_hierarchical_z:     bool,
	use_deferred_shading:   bool,
	allocator:              runtime.Allocator,
}

tile_render_state_init :: proc(
	state: ^Tile_Render_State,
	concurrency: int,
	allocator := context.allocator,
) -> bool {
	state^ = Tile_Render_State {
		allocator            = allocator,
		use_hierarchical_z   = true,
		use_deferred_shading = true,
	}
	if !executor_init(&state.executor, concurrency, allocator) {
		return false
	}

	state.shadow_map = floor.shadow_map_init(allocator)
	state.thread_prepared = make([dynamic][dynamic]floor.Prepared_Triangle, allocator)
	state.thread_shadow_prepared = make([dynamic][dynamic]floor.Prepared_Triangle, allocator)
	state.thread_diagnostics = make([dynamic]floor.Stats_Local, allocator)
	return true
}

tile_render_state_destroy :: proc(state: ^Tile_Render_State) {
	allocator := state.allocator
	executor_destroy(&state.executor)
	tile_bins_destroy(&state.bins)
	for &chunk in state.thread_prepared {
		delete(chunk)
	}

	delete(state.thread_prepared)
	for &chunk in state.thread_shadow_prepared {
		delete(chunk)
	}

	delete(state.thread_shadow_prepared)
	delete(state.thread_diagnostics)
	floor.shadow_map_destroy(&state.shadow_map, allocator)
	state^ = Tile_Render_State {
		allocator = allocator,
	}
}

// Sizes per-worker scratch for a viewport and mesh. Reserve keeps capacity,
// so repeat frames with the same sizes allocate nothing.
tile_render_state_reserve :: proc(state: ^Tile_Render_State, width, height, triangle_count: int) {
	worker_count := executor_concurrency(&state.executor)
	tile_bins_reserve(&state.bins, width, height, tile_bin_count(&state.bins) * 8)
	resize(&state.thread_prepared, worker_count)
	resize(&state.thread_shadow_prepared, worker_count)
	resize(&state.thread_diagnostics, worker_count)
	chunk_reserve := (triangle_count + worker_count - 1) / worker_count * 8 + 1
	for &chunk in state.thread_prepared {
		clear(&chunk)
		reserve(&chunk, chunk_reserve)
	}
	for &chunk in state.thread_shadow_prepared {
		clear(&chunk)
		reserve(&chunk, chunk_reserve)
	}
}

Tiled_Prepare_Ctx :: struct {
	vertex_fn:    meshprep.Vertex_Fn,
	user:         rawptr,
	mesh:         ^assets.Mesh,
	width:        int,
	height:       int,
	guard_band:   f32,
	work_count:   int,
	worker_count: int,
	out:          ^[dynamic][dynamic]floor.Prepared_Triangle,
	failed:       ^int, // atomic flag
	diagnostics:  ^[dynamic]floor.Stats_Local,
	chunks:       []assets.SceneChunk,
	mvp:          vmath.Mat4,
	lod:          vmath.Vec3,
	double_sided: bool,
	is_depth:     bool,
}

// Erased-storage boundary (like Tile_Fn): ctx storage is rebuilt per
// render call, so the cast pair below is the only type erasure left on
// this path.
tiled_prepare_worker :: proc(ctx: ^Tiled_Prepare_Ctx, worker: int) {
	if ctx.is_depth {
		depth_fn := cast(proc(
			user: ^Depth_Shader,
			position: vmath.Vec3,
			uv: vmath.Vec2,
			normal: vmath.Vec3,
			tangent: vmath.Vec4,
		) -> raster.Clip_Vertex)ctx.vertex_fn
		tiled_prepare_worker_impl(Depth_Shader, depth_fn, (^Depth_Shader)(ctx.user), ctx, worker)
	} else {
		floor_fn := cast(proc(
			user: ^floor.Shader,
			position: vmath.Vec3,
			uv: vmath.Vec2,
			normal: vmath.Vec3,
			tangent: vmath.Vec4,
		) -> raster.Clip_Vertex)ctx.vertex_fn
		tiled_prepare_worker_impl(floor.Shader, floor_fn, (^floor.Shader)(ctx.user), ctx, worker)
	}
}

@(private = "file")
tiled_prepare_worker_impl :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	c: ^Tiled_Prepare_Ctx,
	worker: int,
) {
	begin, end := partition_range(c.work_count, c.worker_count, worker)
	prepared := &c.out[worker]
	clear(prepared)

	scratch: floor.Stats_Local
	local := &scratch
	if c.diagnostics != nil {
		local = &c.diagnostics[worker]
	}
	if len(c.chunks) == 0 {
		if !meshprep.prepare_mesh_range_tracked(
			Ctx,
			vertex_fn,
			user,
			c.mesh,
			c.width,
			c.height,
			c.guard_band,
			begin,
			end,
			prepared,
			local,
			false,
			c.double_sided,
		) {
			sync.atomic_store(c.failed, 1)
		}
		return
	}

	triangle_count := len(c.mesh.indices) / 3
	for chunk_index in begin ..< end {
		chunk := c.chunks[chunk_index]
		local.source_chunks += 1
		if assets.chunk_outside_clip_frustum(c.mvp, chunk, c.guard_band) {
			local.frustum_rejected_chunks += 1
			continue
		}

		_ = assets.chunk_distance_to(chunk, c.lod)
		last := min(chunk.first_triangle + chunk.triangle_count, triangle_count)
		if !meshprep.prepare_mesh_range_tracked(
			Ctx,
			vertex_fn,
			user,
			c.mesh,
			c.width,
			c.height,
			c.guard_band,
			chunk.first_triangle,
			last,
			prepared,
			local,
			false,
			c.double_sided,
		) {
			sync.atomic_store(c.failed, 1)
			return
		}
	}
}

// Serial draw of the whole mesh through the tiled path: parallel prepare,
// CSR binning, then one worker per tile rasterizing its bin with a tile
// region. Per-tile lists are in global input order, and tiles are disjoint,
// so output is bit-identical to the serial draw.
// When chunks are bound, workers partition the chunk list in input order,
// cull each chunk, and append surviving triangle ranges in global order.
draw_tiled_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^floor.Shader,
	mesh: ^assets.Mesh,
	guard_band: f32,
	state: ^Tile_Render_State,
	allow_allocation: bool,
	diagnostics: ^floor.Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
) -> bool {
	width, height := fb.width, fb.height
	triangle_count := len(mesh.indices) / 3
	worker_count := executor_concurrency(&state.executor)
	if allow_allocation {
		tile_render_state_reserve(state, width, height, triangle_count)
	}

	have_diagnostics := len(state.thread_diagnostics) == worker_count
	if have_diagnostics {
		for &slot in state.thread_diagnostics {
			slot = {}
		}
	}

	failed := 0
	thread_diagnostics: ^[dynamic]floor.Stats_Local
	if have_diagnostics {
		thread_diagnostics = &state.thread_diagnostics
	}
	prepare_ctx := Tiled_Prepare_Ctx {
		vertex_fn    = cast(meshprep.Vertex_Fn)floor.vertex,
		user         = shader,
		mesh         = mesh,
		width        = width,
		height       = height,
		guard_band   = guard_band,
		work_count   = triangle_count if len(chunks) == 0 else len(chunks),
		worker_count = worker_count,
		out          = &state.thread_prepared,
		failed       = &failed,
		diagnostics  = thread_diagnostics,
		chunks       = chunks,
		mvp          = shader.model_view_projection,
		lod          = lod,
		double_sided = shader.material.double_sided,
	}

	executor_execute(
		Tiled_Prepare_Ctx,
		&state.executor,
		worker_count,
		&prepare_ctx,
		tiled_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}
	if have_diagnostics {
		for &slot in state.thread_diagnostics {
			floor.diagnostics_merge(&slot, diagnostics)
		}
	}

	bin_triangles(&state.bins, &state.thread_prepared, width, height, &state.executor)
	hiz_culled := 0
	hiz_culled_ptr: ^int = nil
	if state.use_hierarchical_z && diagnostics != nil {
		hiz_culled_ptr = &hiz_culled
	}
	raster_ctx := Tiled_Raster_Ctx {
		fb         = fb,
		shader     = shader,
		state      = state,
		pbr        = shader.shading == .Pbr,
		hiz_culled = hiz_culled_ptr,
	}

	executor_execute(
		Tiled_Raster_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&raster_ctx,
		tiled_raster_worker,
	)
	if hiz_culled_ptr != nil {
		diagnostics.hiz_culled_camera_submissions += u64(sync.atomic_load(&hiz_culled))
	}
	return true
}

Tiled_Raster_Ctx :: struct {
	fb:         ^memory.Framebuffer,
	shader:     ^floor.Shader,
	state:      ^Tile_Render_State,
	pbr:        bool,
	hiz_culled: ^int,
}

@(private = "file")
tiled_raster_worker :: proc(ctx: ^Tiled_Raster_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	if len(tile_bin_indices(bins, tile)) == 0 {
		return
	}
	tile_x := tile % bins.columns
	tile_y := tile / bins.columns
	region := raster.Raster_Region {
		min_x = tile_x * RASTER_TILE_SIZE,
		min_y = tile_y * RASTER_TILE_SIZE,
		max_x = min((tile_x + 1) * RASTER_TILE_SIZE, c.fb.width),
		max_y = min((tile_y + 1) * RASTER_TILE_SIZE, c.fb.height),
	}

	hiz: raster.HiZ_Pyramid
	hiz_ptr: ^raster.HiZ_Pyramid = nil
	if c.state.use_hierarchical_z {
		raster.depth_hierarchy_build(&hiz, c.fb.depth, c.fb.width, region)
		hiz_ptr = &hiz
	}
	if c.state.use_deferred_shading && c.pbr {
		buffer := &deferred_pbr_buffer
		deferred_pbr_reset(buffer)
		for packed in tile_bin_indices(bins, tile) {
			worker := unpack_triangle_worker(packed)
			local := unpack_triangle_local(packed)
			tri := &c.state.thread_prepared[worker][local]
			if hiz_ptr != nil && raster.depth_hierarchy_culls_triangle(hiz_ptr, tri.setup) {
				if c.hiz_culled != nil {
					sync.atomic_add(c.hiz_culled, 1)
				}
				continue
			}
			rasterize_prepared_deferred_pbr(c.fb, tri, region, hiz_ptr, buffer)
		}
		shade_deferred_pbr_tile(c.fb, c.shader, region, buffer)
	} else if c.state.use_deferred_shading {
		buffer := &deferred_diffuse_buffer
		deferred_diffuse_reset(buffer)
		for packed in tile_bin_indices(bins, tile) {
			worker := unpack_triangle_worker(packed)
			local := unpack_triangle_local(packed)
			tri := &c.state.thread_prepared[worker][local]
			if hiz_ptr != nil && raster.depth_hierarchy_culls_triangle(hiz_ptr, tri.setup) {
				if c.hiz_culled != nil {
					sync.atomic_add(c.hiz_culled, 1)
				}
				continue
			}
			rasterize_prepared_deferred_diffuse(c.fb, tri, region, hiz_ptr, buffer)
		}
		shade_deferred_diffuse_tile(c.fb, c.shader, region, buffer)
	} else {
		for packed in tile_bin_indices(bins, tile) {
			worker := unpack_triangle_worker(packed)
			local := unpack_triangle_local(packed)
			tri := &c.state.thread_prepared[worker][local]
			if hiz_ptr != nil && raster.depth_hierarchy_culls_triangle(hiz_ptr, tri.setup) {
				if c.hiz_culled != nil {
					sync.atomic_add(c.hiz_culled, 1)
				}
				continue
			}
			if c.pbr {
				floor.rasterize_prepared_pbr(c.fb, c.shader, tri, region, hiz_ptr)
			} else {
				floor.rasterize_prepared_diffuse(c.fb, c.shader, tri, region, hiz_ptr)
			}
		}
	}
}

// Depth-only shadow pass over tiles: parallel prepare into per-worker
// scratch, CSR binning, then one worker per shadow-map tile rasterizing
// depth with a no-op fragment.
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
	worker_count := executor_concurrency(&state.executor)
	if len(state.thread_shadow_prepared) != worker_count {
		resize(&state.thread_shadow_prepared, worker_count)
	}

	triangle_count := len(mesh.indices) / 3
	chunk_reserve := (triangle_count + worker_count - 1) / worker_count * 8 + 1
	for &chunk in state.thread_shadow_prepared {
		clear(&chunk)
		reserve(&chunk, chunk_reserve)
	}
	depth_shader := Depth_Shader {
		model_view_projection = light_view_projection,
	}

	failed := 0
	prepare_ctx := Tiled_Prepare_Ctx {
		vertex_fn    = cast(meshprep.Vertex_Fn)depth_vertex,
		is_depth     = true,
		user         = &depth_shader,
		mesh         = mesh,
		width        = floor.SHADOW_MAP_SIZE,
		height       = floor.SHADOW_MAP_SIZE,
		guard_band   = 1,
		work_count   = triangle_count if len(chunks) == 0 else len(chunks),
		worker_count = worker_count,
		out          = &state.thread_shadow_prepared,
		failed       = &failed,
		chunks       = chunks,
		mvp          = light_view_projection,
		lod          = lod,
		double_sided = double_sided,
	}

	executor_execute(
		Tiled_Prepare_Ctx,
		&state.executor,
		worker_count,
		&prepare_ctx,
		tiled_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}

	bin_triangles(
		&state.bins,
		&state.thread_shadow_prepared,
		floor.SHADOW_MAP_SIZE,
		floor.SHADOW_MAP_SIZE,
		&state.executor,
	)
	if clear_map {
		floor.shadow_map_clear(shadow)
	}
	shadow_ctx := Tiled_Shadow_Ctx {
		depth = shadow.depth,
		size  = floor.SHADOW_MAP_SIZE,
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

// Renders every submesh's depth into the shared shadow map (cleared once
// before the first), so parts shadow each other correctly.
shadow_map_tiled_multi :: proc(
	state: ^Tile_Render_State,
	light_view_projection: vmath.Mat4,
	submeshes: ^[dynamic]gltf.Submesh,
) -> bool {
	for i in 0 ..< len(submeshes^) {
		if !shadow_map_tiled(
			&state.shadow_map,
			light_view_projection,
			&submeshes^[i].mesh,
			state,
			nil,
			{},
			i == 0,
			submeshes^[i].material.factors.double_sided,
		) {
			return false
		}
	}
	return true
}

Tiled_Shadow_Ctx :: struct {
	depth: []f32,
	size:  int,
	state: ^Tile_Render_State,
}

@(private = "file")
tiled_shadow_worker :: proc(ctx: ^Tiled_Shadow_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	if len(tile_bin_indices(bins, tile)) == 0 {
		return
	}
	tile_x := tile % bins.columns
	tile_y := tile / bins.columns
	region := raster.Raster_Region {
		min_x = tile_x * RASTER_TILE_SIZE,
		min_y = tile_y * RASTER_TILE_SIZE,
		max_x = min((tile_x + 1) * RASTER_TILE_SIZE, c.size),
		max_y = min((tile_y + 1) * RASTER_TILE_SIZE, c.size),
	}
	for packed in tile_bin_indices(bins, tile) {
		worker := unpack_triangle_worker(packed)
		local := unpack_triangle_local(packed)
		tri := &c.state.thread_shadow_prepared[worker][local]
		rasterize_shadow_setup(c.depth, c.size, tri, region)
	}
}

// Serial-equivalent scene render through the tile state. Setup matches
// scene_pbr exactly; only preparation and rasterization are tiled.
scene_tiled :: proc(
	fb: ^memory.Framebuffer,
	mesh: ^assets.Mesh,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.FREE_LOOK_CAMERA,
	state: ^Tile_Render_State,
	shadows_enabled: bool,
	shading: floor.Shading,
	diagnostics: ^floor.Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
	clear_framebuffer := true,
	shadows_pre_rendered := false,
) -> bool {
	if diagnostics != nil {
		floor.diagnostics_reset(diagnostics)
	}
	if !assets.valid_scene_chunks(chunks, len(mesh.indices) / 3) {
		return false
	}

	draw_state, ok := pbr_draw_state(fb, textures, material, cam, shading, clear_framebuffer)
	if !ok {
		return false
	}
	if shadows_enabled {
		if !shadows_pre_rendered {
			if !shadow_map_tiled(
				&state.shadow_map,
				draw_state.light_view_projection,
				mesh,
				state,
				chunks,
				lod,
				true,
				material.double_sided,
			) {
				return false
			}
		}
		draw_state.shader.shadow_map = &state.shadow_map
	}
	return draw_tiled_mesh(fb, &draw_state.shader, mesh, 1, state, true, diagnostics, chunks, lod)
}

// Owns a Tile_Render_State with resolved worker concurrency.
Tile_Renderer :: struct {
	state: Tile_Render_State,
}

tile_renderer_init :: proc(
	renderer: ^Tile_Renderer,
	concurrency: int,
	allocator := context.allocator,
) -> bool {
	workers := resolve_tile_workers(hardware_concurrency(), concurrency)
	return tile_render_state_init(&renderer.state, workers, allocator)
}

tile_renderer_destroy :: proc(renderer: ^Tile_Renderer) {
	tile_render_state_destroy(&renderer.state)
}
