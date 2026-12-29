package tiled

import "base:runtime"
import "core:slice"
import "core:sync"
import "src:camera"
import executors "src:executor"
import "src:framebuffer"
import "src:logs"
import meshes "src:mesh"
import pbrs "src:pbr"
import "src:raster"
import "src:shade"
import "src:shadow"
import "src:texture"

// One mesh with its textures and material, drawn in list order.
Draw :: struct {
	mesh:     ^meshes.Mesh,
	textures: Pbr_Scene_Textures,
	material: pbrs.Material,
	chunks:   []meshes.Chunk,
}

// One mesh rendered into a shadow map.
Shadow_Caster :: struct {
	mesh:         ^meshes.Mesh,
	double_sided: bool,
	chunks:       []meshes.Chunk,
	cutout:       shade.Cutout, // holes its alpha cuts in the shadow
}

// A run of one draw's triangles that survived chunk culling.
Work_Range :: struct {
	mesh:           ^meshes.Mesh,
	draw:           u32,
	double_sided:   bool,
	first_triangle: int,
	count:          int,
}

// Persistent per-worker scratch plus the executor and bins, retained across
// frames so steady-state rendering allocates nothing.
State :: struct {
	executor:               executors.Executor,
	bins:                   Tile_Bins,
	thread_prepared:        [dynamic][dynamic]shade.Prepared_Triangle,
	thread_pending:         [dynamic][dynamic]shade.Pending_Triangle,
	thread_clipped:         [dynamic][dynamic]shade.Prepared_Triangle,
	thread_shadow_prepared: [dynamic][dynamic]shade.Shadow_Triangle,
	thread_diagnostics:     [dynamic]shade.Stats_Local,
	draw_shaders:           [dynamic]shade.Shader,
	draw_meshes:            [dynamic]^meshes.Mesh,
	work_ranges:            [dynamic]Work_Range,
	shadow_map:             shadow.Map,
	soft_shadow:            shadow.Soft,
	active:                 shade.Shadow_Source, // whichever map was rendered last
	cutout_shader:          Depth_Shader, // of the last pass; work_ranges points at it
	use_hierarchical_z:     bool,
	use_deferred_shading:   bool,
	history:                History,
	has_blend:              bool, // some draw of this pass is alpha blended
	allocator:              runtime.Allocator,
}

state_init :: proc(state: ^State, concurrency: int, allocator := context.allocator) -> bool {
	state^ = State {
		allocator            = allocator,
		use_deferred_shading = true,
	}
	if !executors.init(&state.executor, concurrency, allocator) {
		return false
	}

	state.shadow_map = shadow.init(allocator)
	state.soft_shadow.depth = make([]f32, shadow.SOFT_SIZE * shadow.SOFT_SIZE, allocator)
	state.soft_shadow.blocks = make(
		[]shadow.Block,
		shadow.SOFT_BLOCKS * shadow.SOFT_BLOCKS,
		allocator,
	)

	state.thread_prepared = make([dynamic][dynamic]shade.Prepared_Triangle, allocator)
	state.thread_pending = make([dynamic][dynamic]shade.Pending_Triangle, allocator)
	state.thread_clipped = make([dynamic][dynamic]shade.Prepared_Triangle, allocator)
	state.thread_shadow_prepared = make([dynamic][dynamic]shade.Shadow_Triangle, allocator)
	state.thread_diagnostics = make([dynamic]shade.Stats_Local, allocator)
	state.draw_shaders = make([dynamic]shade.Shader, allocator)
	state.draw_meshes = make([dynamic]^meshes.Mesh, allocator)
	state.work_ranges = make([dynamic]Work_Range, allocator)
	history_init(&state.history, allocator)
	return true
}

state_destroy :: proc(state: ^State) {
	allocator := state.allocator
	executors.destroy(&state.executor)
	tile_bins_destroy(&state.bins)
	for &chunk in state.thread_prepared {
		delete(chunk)
	}

	delete(state.thread_prepared)
	for &chunk in state.thread_pending {
		delete(chunk)
	}

	delete(state.thread_pending)
	for &chunk in state.thread_clipped {
		delete(chunk)
	}

	delete(state.thread_clipped)
	for &chunk in state.thread_shadow_prepared {
		delete(chunk)
	}

	delete(state.thread_shadow_prepared)
	delete(state.thread_diagnostics)
	delete(state.draw_shaders)
	delete(state.draw_meshes)
	delete(state.work_ranges)
	history_destroy(&state.history)
	shadow.destroy(&state.shadow_map, allocator)
	delete(state.soft_shadow.depth, allocator)
	delete(state.soft_shadow.blocks, allocator)
	state^ = State {
		allocator = allocator,
	}
}

Tiled_Raster_Ctx :: struct {
	fb:              ^framebuffer.Framebuffer,
	state:           ^State,
	pbr:             bool,
	clear:           bool,
	coarse_contrast: f32,
	hiz_culled:      ^int,
	reuse:           ^Reuse, // nil: the last frame is neither read nor kept
}

// One pass of a frame: how it is shaded, lit and cleared, and how much
// coarse shading and history reuse it may use.
Pass :: struct {
	shading:         shade.Shading,
	shadows:         bool,
	clear:           bool,
	coarse_contrast: f32, // up to which smooth quads are shaded coarsely; 0 = never
	// Up to which a colour may differ from the last frame's to be reused; 0 = never.
	reuse_contrast:  f32,
	diagnostics:     ^shade.Stats,
}

@(private)
binned_triangle :: proc(prepared: [dynamic][dynamic]$T, packed: u64) -> ^T {
	return &prepared[unpack_triangle_worker(packed)][unpack_triangle_local(packed)]
}

@(private)
triangle_source :: proc(state: ^State) -> Triangle_Source {
	return {
		shaders = state.draw_shaders[:],
		meshes = state.draw_meshes[:],
		clipped = state.thread_clipped[:],
	}
}

@(private)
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
	source: ^Triangle_Source,
	tri: ^shade.Pending_Triangle,
) -> bool {
	if hiz == nil || !raster.depth_hierarchy_culls_triangle(hiz, pending_setup(source, tri)) {
		return false
	}
	if c.hiz_culled != nil {
		sync.atomic_add(c.hiz_culled, 1)
	}
	return true
}

// Blended triangles come after all others, farthest first (reverse-Z); the
// rest keeps draw order, which the packed index follows.
@(private = "file")
composite_before :: proc(i, j: u64, user: rawptr) -> bool {
	state := (^State)(user)
	a, b := binned_triangle(state.thread_pending, i), binned_triangle(state.thread_pending, j)
	a_blend := state.draw_shaders[a.draw].material.alpha_mode == .Blend
	b_blend := state.draw_shaders[b.draw].material.alpha_mode == .Blend
	if a_blend != b_blend {
		return b_blend
	}
	if a_blend {
		a_depth := a.z[0] + a.z[1] + a.z[2]
		b_depth := b.z[0] + b.z[1] + b.z[2]
		if a_depth != b_depth {
			return a_depth < b_depth
		}
	}
	return i < j
}

// Rasterizes one tile's bin. Opaque draws are deferred when enabled, so that a
// pixel is shaded once however many draws cover it; blended triangles are shaded
// forward, and so are masked ones without PBR shading.
@(private = "file")
tiled_raster_worker :: proc(ctx: ^Tiled_Raster_Ctx, tile: int) {
	c := ctx
	bins := &c.state.bins
	bin := tile_bin_indices(bins, tile)
	region := tile_region(bins.columns, tile, c.fb.width, c.fb.height)
	defer if c.reuse != nil {
		keep_tile(c.reuse, c.fb, region, tile, len(bin) == 0)
	}
	if c.clear {
		tile_x, tile_y := tile % bins.columns, tile / bins.columns
		// An empty tile left clear by an earlier frame needs no writes.
		if len(bin) == 0 && framebuffer.tile_is_clear(c.fb, tile_x, tile_y, SCENE_CLEAR_COLOR) {
			return
		}
		framebuffer.clear_tile(c.fb, tile_x, tile_y, SCENE_CLEAR_COLOR, 0)
	}
	if len(bin) == 0 {
		return
	}

	hiz: raster.HiZ_Pyramid
	hiz_ptr: ^raster.HiZ_Pyramid = nil
	if c.state.use_hierarchical_z {
		raster.depth_hierarchy_build(&hiz, c.fb.depth, c.fb.width, region)
		hiz_ptr = &hiz
	}

	pending := c.state.thread_pending
	source := triangle_source(c.state)
	shaders := source.shaders
	if c.state.has_blend {
		slice.sort_by_with_data(bin, composite_before, c.state)
	}

	shading: shade.Shading = .Pbr if c.pbr else .Diffuse
	contrast := c.coarse_contrast
	buffer := &deferred_buffer
	occlusion: Tile_Occlusion
	for packed in bin {
		tri := binned_triangle(pending, packed)
		if tile_occludes(&occlusion, c.fb, region, tri) || hiz_culls(c, hiz_ptr, &source, tri) {
			continue
		}

		mode := shaders[tri.draw].material.alpha_mode
		deferred := c.state.use_deferred_shading && (mode == .Opaque || mode == .Mask && c.pbr)
		if !deferred || deferred_buffer_full(buffer, tri.draw) {
			shade_deferred_tile(c.fb, &source, region, buffer, shading, contrast, c.reuse)
		}
		if deferred {
			rasterize_prepared_deferred(c.fb, &source, tri, region, hiz_ptr, buffer)
		} else {
			prepared: shade.Prepared_Triangle = ---
			prepared.setup, prepared.draw = pending_setup(&source, tri), tri.draw
			fetch_triangle(&source, tri, &prepared.vertices)
			shade.rasterize_prepared(c.fb, &shaders[tri.draw], &prepared, shading, region, hiz_ptr)
		}
	}
	shade_deferred_tile(c.fb, &source, region, buffer, shading, contrast, c.reuse)
}

@(private = "file")
CLEAR_ROWS :: 32

// Empties the depth plane and leaves the colours, for a frame that is to be covered
// whole.
clear_depth :: proc(fb: ^framebuffer.Framebuffer, renderer: ^Renderer) {
	clear_band :: proc(fb: ^framebuffer.Framebuffer, first, last: int) {
		slice.fill(fb.depth[first * fb.width:last * fb.width], 0)
	}
	executors.execute_rows(
		framebuffer.Framebuffer,
		&renderer.state.executor,
		fb.height,
		CLEAR_ROWS,
		fb,
		clear_band,
	)
}

// Serial-equivalent scene render through the tile state: every draw is
// prepared and binned in one dispatch, then each tile composites them in list
// order. With shadows enabled the state's shadow map must already be rendered.
draw :: proc(fb: ^framebuffer.Framebuffer, draws: []Draw, cam: camera.Camera, state: ^State, pass: Pass) -> bool {
	prepare_draws(fb, draws, cam, state, pass.shadows, pass.shading, pass.diagnostics) or_return
	hiz_culled := 0
	// A blended surface would leave its colour on the one behind it.
	reuse: Reuse
	reusing :=
		pass.reuse_contrast > 0 &&
		state.use_deferred_shading &&
		fb.hdr != nil &&
		pass.shading == .Pbr &&
		cam.jitter == {} &&
		!state.has_blend &&
		history_begin(&state.history, &reuse, fb, cam, pass.reuse_contrast)

	raster_ctx := Tiled_Raster_Ctx {
		fb              = fb,
		state           = state,
		pbr             = pass.shading == .Pbr,
		clear           = pass.clear,
		coarse_contrast = pass.coarse_contrast,
		hiz_culled      = &hiz_culled if state.use_hierarchical_z && pass.diagnostics != nil else nil,
		reuse           = &reuse if reusing else nil,
	}

	executors.execute_interruptible(
		Tiled_Raster_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&raster_ctx,
		tiled_raster_worker,
	)
	if reusing {
		history_end(&state.history, &reuse)
		// Tiles left out hold nothing to reuse.
		state.history.valid &&= !state.executor.stopped
	}
	if raster_ctx.hiz_culled != nil {
		pass.diagnostics.hiz_culled_camera_submissions += u64(sync.atomic_load(&hiz_culled))
	}
	return true
}

// Builds every draw's shader, then prepares and bins its triangles into the
// state, ready for a per-tile pass.
@(private)
prepare_draws :: proc(
	fb: ^framebuffer.Framebuffer,
	draws: []Draw,
	cam: camera.Camera,
	state: ^State,
	shadows_enabled: bool,
	shading: shade.Shading,
	diagnostics: ^shade.Stats,
) -> bool {
	if diagnostics != nil {
		shade.diagnostics_reset(diagnostics)
	}

	clear(&state.draw_shaders)
	clear(&state.draw_meshes)
	state.has_blend = false
	for &draw, i in draws {
		state.has_blend |= draw.material.alpha_mode == .Blend
		if !usable_chunks(i, draw.chunks, len(draw.mesh.indices) / 3) {
			return false
		}

		draw_shader, ok := pbr_shader(fb.width, fb.height, &draw.textures, draw.material, cam, shading)
		if !ok {
			logs.error(.Render, "in draw %d of %d", i, len(draws))
			return false
		}
		if shadows_enabled {
			draw_shader.shadow = state.active
			if soft, is_soft := state.active.(^shadow.Soft); is_soft {
				draw_shader.light_view_projection = soft.view
			}
		}

		append(&state.draw_shaders, draw_shader)
		append(&state.draw_meshes, draw.mesh)
	}

	clear(&state.work_ranges)
	stats: shade.Stats_Local
	total := 0
	for draw, i in draws {
		shader := &state.draw_shaders[i]
		total += append_work_ranges(
			&state.work_ranges,
			{mesh = draw.mesh, draw = u32(i), double_sided = shader.material.double_sided},
			draw.chunks,
			shader.model_view_projection,
			&stats,
		)
	}

	width, height := fb.width, fb.height
	tile_bins_reserve(&state.bins, width, height, tile_bin_count(&state.bins) * 8)
	worker_count := executors.concurrency(&state.executor)
	shares := prepare_shares(worker_count, total, tile_bin_count(&state.bins))
	reserve_prepared(&state.thread_pending, shares, total)
	resize(&state.thread_prepared, max(shares, len(state.thread_prepared)))
	resize(&state.thread_clipped, max(shares, len(state.thread_clipped)))
	resize(&state.thread_diagnostics, shares)
	for &slot in state.thread_diagnostics {
		slot = {}
	}

	failed := 0
	prepare_ctx := Pending_Prepare_Ctx {
		state       = state,
		total       = total,
		width       = width,
		height      = height,
		share_count = shares,
		failed      = &failed,
	}
	executors.execute(
		Pending_Prepare_Ctx,
		&state.executor,
		shares,
		&prepare_ctx,
		pending_prepare_worker,
	)
	if sync.atomic_load(&failed) != 0 {
		return false
	}

	shade.diagnostics_merge(&stats, diagnostics)
	for &slot in state.thread_diagnostics {
		shade.diagnostics_merge(&slot, diagnostics)
	}

	bin_triangles(&state.bins, state.thread_pending[:shares], width, height, &state.executor)
	return true
}

@(private = "file")
usable_chunks :: proc(draw: int, chunks: []meshes.Chunk, triangles: int) -> bool {
	if !meshes.valid_chunks(chunks, triangles) {
		logs.error(
			.Render,
			"draw %d: its %d chunks do not cover its %d triangles",
			draw,
			len(chunks),
			triangles,
		)
		return false
	}
	return true
}

// One-mesh scene render that also renders the mesh's shadow map unless the
// caller already did.
draw_mesh :: proc(
	fb: ^framebuffer.Framebuffer,
	one: Draw,
	cam: camera.Camera,
	state: ^State,
	pass: Pass,
	shadows_pre_rendered := false,
) -> bool {
	if pass.shadows && !shadows_pre_rendered {
		if !usable_chunks(0, one.chunks, len(one.mesh.indices) / 3) {
			return false
		}

		one_textures := one.textures
		draw_shader, ok := pbr_shader(fb.width, fb.height, &one_textures, one.material, cam, pass.shading)
		if !ok ||
		   !shadow_map(
				   &state.shadow_map,
				   draw_shader.light_view_projection,
				   one.mesh,
				   state,
				   one.chunks,
				   one.material.double_sided,
			   ) {
			return false
		}
	}

	draws := [1]Draw{one}
	return draw(fb, draws[:], cam, state, pass)
}

// Lets `stop` cut short the drawing from now on, leaving the picture half done; nil
// ends that. It is asked often, on the thread that draws.
interrupt_when :: proc(renderer: ^Renderer, stop: executors.Stop_Fn, data: rawptr) {
	executors.stop_when(&renderer.state.executor, stop, data)
}

// Whether `interrupt_when` cut something short since it was last called.
interrupted :: proc(renderer: ^Renderer) -> bool {
	return renderer.state.executor.stopped
}

// Owns a State with resolved worker concurrency.
Renderer :: struct {
	state:       State,
	antialiased: [dynamic]u32, // antialias output, reused between frames
	lumas:       [dynamic]u8, // brightness of its input
	occlusion:   Occlusion_Buffers,
	bloom:       Bloom_Buffers,
	captured:    texture.Texture, // capture_frame's copy, reused between frames
}

renderer_init :: proc(
	renderer: ^Renderer,
	concurrency: int,
	allocator := context.allocator,
) -> bool {
	hardware := executors.hardware_concurrency()
	workers := executors.resolve_workers(hardware, concurrency)
	logs.info(.Render, "drawing on %d threads (%d CPUs visible)", workers, hardware)
	renderer.antialiased = make([dynamic]u32, allocator)
	renderer.lumas = make([dynamic]u8, allocator)
	return state_init(&renderer.state, workers, allocator)
}

// How many threads draw.
worker_count :: proc(renderer: ^Renderer) -> int {
	return executors.concurrency(&renderer.state.executor)
}

renderer_destroy :: proc(renderer: ^Renderer) {
	delete(renderer.antialiased)
	delete(renderer.lumas)
	texture.destroy(&renderer.captured)
	occlusion_destroy(&renderer.occlusion)
	bloom_destroy(&renderer.bloom)
	state_destroy(&renderer.state)
}
