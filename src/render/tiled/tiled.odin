package tiled

import "base:runtime"
import "core:slice"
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

// One mesh with its textures and material, drawn in list order.
Frame_Draw :: struct {
	mesh:     ^assets.Mesh,
	textures: Pbr_Scene_Textures,
	material: pbr.Material,
	chunks:   []assets.SceneChunk,
}

// One mesh rendered into a shadow map.
Shadow_Caster :: struct {
	mesh:         ^assets.Mesh,
	double_sided: bool,
	chunks:       []assets.SceneChunk,
}

// A run of one draw's triangles that survived chunk culling.
Work_Range :: struct {
	mesh:           ^assets.Mesh,
	user:           rawptr, // the draw's vertex shader state, nil for shadow casters
	draw:           u32,
	double_sided:   bool,
	first_triangle: int,
	count:          int,
}

// Persistent per-worker scratch plus the executor and bins, retained across
// frames so steady-state rendering allocates nothing.
Tile_Render_State :: struct {
	executor:               Tile_Executor,
	bins:                   Tile_Bins,
	thread_prepared:        [dynamic][dynamic]floor.Prepared_Triangle,
	thread_shadow_prepared: [dynamic][dynamic]floor.Shadow_Triangle,
	thread_diagnostics:     [dynamic]floor.Stats_Local,
	draw_shaders:           [dynamic]floor.Shader,
	work_ranges:            [dynamic]Work_Range,
	shadow_map:             floor.Shadow_Map,
	soft_shadow:            floor.Soft_Shadow,
	use_soft_shadow:        bool, // the soft map was rendered last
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
		use_deferred_shading = true,
	}
	if !executor_init(&state.executor, concurrency, allocator) {
		return false
	}

	state.shadow_map = floor.shadow_map_init(allocator)
	state.soft_shadow.depth = make(
		[]f32,
		floor.SOFT_SHADOW_SIZE * floor.SOFT_SHADOW_SIZE,
		allocator,
	)
	state.thread_prepared = make([dynamic][dynamic]floor.Prepared_Triangle, allocator)
	state.thread_shadow_prepared = make([dynamic][dynamic]floor.Shadow_Triangle, allocator)
	state.thread_diagnostics = make([dynamic]floor.Stats_Local, allocator)
	state.draw_shaders = make([dynamic]floor.Shader, allocator)
	state.work_ranges = make([dynamic]Work_Range, allocator)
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
	delete(state.draw_shaders)
	delete(state.work_ranges)
	floor.shadow_map_destroy(&state.shadow_map, allocator)
	delete(state.soft_shadow.depth, allocator)
	state^ = Tile_Render_State {
		allocator = allocator,
	}
}

// Sizes per-worker scratch for a triangle total. Reserve keeps capacity, so
// repeat frames with the same sizes allocate nothing.
@(private = "file")
reserve_prepared :: proc(
	prepared: ^[dynamic][dynamic]$T,
	worker_count, triangle_count: int,
) {
	resize(prepared, worker_count)
	for &chunk in prepared {
		clear(&chunk)
		reserve(&chunk, triangle_count / worker_count + 64)
	}
}

// Appends the draw's visible triangle runs and returns their triangle total.
@(private = "file")
append_work_ranges :: proc(
	ranges: ^[dynamic]Work_Range,
	range: Work_Range,
	chunks: []assets.SceneChunk,
	mvp: vmath.Mat4,
	stats: ^floor.Stats_Local,
) -> (
	total: int,
) {
	triangle_count := len(range.mesh.indices) / 3
	range := range
	if len(chunks) == 0 {
		range.count = triangle_count
		append(ranges, range)
		return triangle_count
	}
	for chunk in chunks {
		stats.source_chunks += 1
		if assets.chunk_outside_clip_frustum(mvp, chunk, 1) {
			stats.frustum_rejected_chunks += 1
			continue
		}

		range.first_triangle = chunk.first_triangle
		range.count =
			min(chunk.first_triangle + chunk.triangle_count, triangle_count) - chunk.first_triangle
		append(ranges, range)
		total += range.count
	}
	return total
}

Tiled_Prepare_Ctx :: struct {
	vertex_fn:    meshprep.Vertex_Fn,
	ranges:       []Work_Range,
	total:        int, // triangles across all ranges
	width:        int,
	height:       int,
	worker_count: int,
	out:          ^[dynamic][dynamic]floor.Prepared_Triangle,
	failed:       ^int, // atomic flag
	diagnostics:  ^[dynamic]floor.Stats_Local,
}

// Erased-storage boundary (like Tile_Fn): ctx storage is rebuilt per
// render call, so the cast below is the only type erasure left on this path.
tiled_prepare_worker :: proc(ctx: ^Tiled_Prepare_Ctx, worker: int) {
	floor_fn := cast(proc(
		user: ^floor.Shader,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex)ctx.vertex_fn
	tiled_prepare_worker_impl(floor.Shader, floor_fn, ctx, worker)
}

Tiled_Depth_Prepare_Ctx :: struct {
	ranges:       []Work_Range,
	total:        int, // triangles across all ranges
	mvp:          vmath.Mat4,
	size:         int, // of the square map
	worker_count: int,
	out:          ^[dynamic][dynamic]floor.Shadow_Triangle,
	failed:       ^int, // atomic flag
}

@(private = "file")
tiled_depth_prepare_worker :: proc(c: ^Tiled_Depth_Prepare_Ctx, worker: int) {
	begin, end := partition_range(c.total, c.worker_count, worker)
	offset := 0
	for range in c.ranges {
		if offset >= end {
			return
		}

		low, high := max(begin, offset), min(end, offset + range.count)
		if low < high {
			first := range.first_triangle + low - offset
			if !meshprep.prepare_depth_range(
				c.mvp,
				range.mesh,
				c.size,
				c.size,
				first,
				first + high - low,
				&c.out[worker],
				range.double_sided,
			) {
				sync.atomic_store(c.failed, 1)
				return
			}
		}
		offset += range.count
	}
}

// Prepares this worker's share of the range list, in list order, so the
// concatenated worker output stays in (draw, triangle) order.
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
	c: ^Tiled_Prepare_Ctx,
	worker: int,
) {
	begin, end := partition_range(c.total, c.worker_count, worker)
	prepared := &c.out[worker]
	scratch: floor.Stats_Local
	local := &scratch
	if c.diagnostics != nil {
		local = &c.diagnostics[worker]
	}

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
				Ctx,
				vertex_fn,
				(^Ctx)(range.user),
				range.mesh,
				c.width,
				c.height,
				1,
				first,
				first + high - low,
				prepared,
				local,
				false,
				range.double_sided,
			) {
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

Tiled_Raster_Ctx :: struct {
	fb:         ^memory.Framebuffer,
	state:      ^Tile_Render_State,
	pbr:        bool,
	clear:      bool,
	hiz_culled: ^int,
}

@(private = "file")
binned_triangle :: proc(prepared: [dynamic][dynamic]$T, packed: u64) -> ^T {
	return &prepared[unpack_triangle_worker(packed)][unpack_triangle_local(packed)]
}

@(private = "file")
tile_region :: proc(columns, tile, width, height: int) -> raster.Raster_Region {
	tile_x := tile % columns
	tile_y := tile / columns
	return {
		min_x = tile_x * RASTER_TILE_SIZE,
		min_y = tile_y * RASTER_TILE_SIZE,
		max_x = min((tile_x + 1) * RASTER_TILE_SIZE, width),
		max_y = min((tile_y + 1) * RASTER_TILE_SIZE, height),
	}
}

@(private = "file")
hiz_culls :: proc(
	c: ^Tiled_Raster_Ctx,
	hiz: ^raster.HiZ_Pyramid,
	tri: ^floor.Prepared_Triangle,
) -> bool {
	if hiz == nil || !raster.depth_hierarchy_culls_triangle(hiz, tri.setup) {
		return false
	}
	if c.hiz_culled != nil {
		sync.atomic_add(c.hiz_culled, 1)
	}
	return true
}

// Rasterizes one tile's bin. Deferred shading flushes the G-buffer whenever
// the draw changes, so draws composite in list order.
@(private = "file")
tiled_raster_worker :: proc(ctx: ^Tiled_Raster_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	bin := tile_bin_indices(bins, tile)
	if c.clear {
		tile_x, tile_y := tile % bins.columns, tile / bins.columns
		// An empty tile left clear by an earlier frame needs no writes.
		if len(bin) == 0 && memory.tile_is_clear(c.fb, tile_x, tile_y, SCENE_CLEAR_COLOR) {
			return
		}
		memory.clear_tile(c.fb, tile_x, tile_y, SCENE_CLEAR_COLOR, 0)
	}

	if len(bin) == 0 {
		return
	}

	region := tile_region(bins.columns, tile, c.fb.width, c.fb.height)
	hiz: raster.HiZ_Pyramid
	hiz_ptr: ^raster.HiZ_Pyramid = nil
	if c.state.use_hierarchical_z {
		raster.depth_hierarchy_build(&hiz, c.fb.depth, c.fb.width, region)
		hiz_ptr = &hiz
	}

	prepared := c.state.thread_prepared
	shaders := c.state.draw_shaders[:]
	draw := binned_triangle(prepared, bin[0]).draw
	if c.state.use_deferred_shading && c.pbr {
		buffer := &deferred_pbr_buffer
		deferred_pbr_reset(buffer)
		for packed in bin {
			tri := binned_triangle(prepared, packed)
			if tri.draw != draw {
				shade_deferred_pbr_tile(c.fb, &shaders[draw], region, buffer)
				deferred_pbr_reset(buffer)
				draw = tri.draw
			}
			if !hiz_culls(c, hiz_ptr, tri) {
				rasterize_prepared_deferred_pbr(c.fb, tri, region, hiz_ptr, buffer)
			}
		}
		shade_deferred_pbr_tile(c.fb, &shaders[draw], region, buffer)
	} else if c.state.use_deferred_shading {
		buffer := &deferred_diffuse_buffer
		deferred_diffuse_reset(buffer)
		for packed in bin {
			tri := binned_triangle(prepared, packed)
			if tri.draw != draw {
				shade_deferred_diffuse_tile(c.fb, &shaders[draw], region, buffer)
				deferred_diffuse_reset(buffer)
				draw = tri.draw
			}
			if !hiz_culls(c, hiz_ptr, tri) {
				rasterize_prepared_deferred_diffuse(c.fb, tri, region, hiz_ptr, buffer)
			}
		}
		shade_deferred_diffuse_tile(c.fb, &shaders[draw], region, buffer)
	} else {
		for packed in bin {
			tri := binned_triangle(prepared, packed)
			if hiz_culls(c, hiz_ptr, tri) {
				continue
			}
			if c.pbr {
				floor.rasterize_prepared_pbr(c.fb, &shaders[tri.draw], tri, region, hiz_ptr)
			} else {
				floor.rasterize_prepared_diffuse(c.fb, &shaders[tri.draw], tri, region, hiz_ptr)
			}
		}
	}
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
			{
				mesh = caster.mesh,
				draw = u32(i),
				double_sided = caster.double_sided,
			},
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

	bin_triangles(
		&state.bins,
		&state.thread_shadow_prepared,
		size,
		size,
		&state.executor,
	)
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

// Serial-equivalent scene render through the tile state: every draw is
// prepared and binned in one dispatch, then each tile composites them in list
// order. With shadows enabled the state's shadow map must already be rendered.
scene_tiled_draws :: proc(
	fb: ^memory.Framebuffer,
	draws: []Frame_Draw,
	cam: camera.FREE_LOOK_CAMERA,
	state: ^Tile_Render_State,
	shadows_enabled: bool,
	shading: floor.Shading,
	clear_framebuffer: bool,
	diagnostics: ^floor.Stats = nil,
) -> bool {
	if diagnostics != nil {
		floor.diagnostics_reset(diagnostics)
	}

	clear(&state.draw_shaders)
	for &draw in draws {
		if !assets.valid_scene_chunks(draw.chunks, len(draw.mesh.indices) / 3) {
			return false
		}

		draw_state, ok := pbr_draw_state(fb, &draw.textures, draw.material, cam, shading, false)
		if !ok {
			return false
		}
		if shadows_enabled {
			draw_state.shader.shadow_map = &state.shadow_map
			if state.use_soft_shadow {
				draw_state.shader.soft_shadow = &state.soft_shadow
				draw_state.shader.light_view_projection = state.soft_shadow.view
			}
		}
		append(&state.draw_shaders, draw_state.shader)
	}

	clear(&state.work_ranges)
	stats: floor.Stats_Local
	total := 0
	for draw, i in draws {
		shader := &state.draw_shaders[i]
		total += append_work_ranges(
			&state.work_ranges,
			{
				mesh = draw.mesh,
				user = shader,
				draw = u32(i),
				double_sided = shader.material.double_sided,
			},
			draw.chunks,
			shader.model_view_projection,
			&stats,
		)
	}

	width, height := fb.width, fb.height
	worker_count := executor_concurrency(&state.executor)
	tile_bins_reserve(&state.bins, width, height, tile_bin_count(&state.bins) * 8)
	reserve_prepared(&state.thread_prepared, worker_count, total)
	resize(&state.thread_diagnostics, worker_count)
	for &slot in state.thread_diagnostics {
		slot = {}
	}

	failed := 0
	prepare_ctx := Tiled_Prepare_Ctx {
		vertex_fn    = cast(meshprep.Vertex_Fn)floor.vertex,
		ranges       = state.work_ranges[:],
		total        = total,
		width        = width,
		height       = height,
		worker_count = worker_count,
		out          = &state.thread_prepared,
		failed       = &failed,
		diagnostics  = &state.thread_diagnostics,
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

	floor.diagnostics_merge(&stats, diagnostics)
	for &slot in state.thread_diagnostics {
		floor.diagnostics_merge(&slot, diagnostics)
	}

	bin_triangles(&state.bins, &state.thread_prepared, width, height, &state.executor)
	hiz_culled := 0
	raster_ctx := Tiled_Raster_Ctx {
		fb         = fb,
		state      = state,
		pbr        = shading == .Pbr,
		clear      = clear_framebuffer,
		hiz_culled = &hiz_culled if state.use_hierarchical_z && diagnostics != nil else nil,
	}
	executor_execute(
		Tiled_Raster_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&raster_ctx,
		tiled_raster_worker,
	)
	if raster_ctx.hiz_culled != nil {
		diagnostics.hiz_culled_camera_submissions += u64(sync.atomic_load(&hiz_culled))
	}
	return true
}

// One-mesh scene render that also renders the mesh's shadow map unless the
// caller already did.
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
	if shadows_enabled && !shadows_pre_rendered {
		if !assets.valid_scene_chunks(chunks, len(mesh.indices) / 3) {
			return false
		}

		draw_state, ok := pbr_draw_state(fb, textures, material, cam, shading, false)
		if !ok ||
		   !shadow_map_tiled(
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

	draws := [1]Frame_Draw{{mesh, textures^, material, chunks}}
	return scene_tiled_draws(
		fb,
		draws[:],
		cam,
		state,
		shadows_enabled,
		shading,
		clear_framebuffer,
		diagnostics,
	)
}

// Owns a Tile_Render_State with resolved worker concurrency.
Tile_Renderer :: struct {
	state:       Tile_Render_State,
	antialiased: [dynamic]u32, // antialias_tiled output, reused between frames
}

tile_renderer_init :: proc(
	renderer: ^Tile_Renderer,
	concurrency: int,
	allocator := context.allocator,
) -> bool {
	workers := resolve_tile_workers(hardware_concurrency(), concurrency)
	renderer.antialiased = make([dynamic]u32, allocator)
	return tile_render_state_init(&renderer.state, workers, allocator)
}

tile_renderer_destroy :: proc(renderer: ^Tile_Renderer) {
	delete(renderer.antialiased)
	tile_render_state_destroy(&renderer.state)
}
