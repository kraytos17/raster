package render

import "core:time"
import "src:backdrop"
import "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:lod"
import "src:logs"
import materials "src:material"
import meshes "src:mesh"
import "src:openness"
import "src:post"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"
import "src:vmath"

bind_submesh_textures :: proc(
	material: ^materials.Loaded,
	textures: ^tiled.Pbr_Scene_Textures,
	white: ^texture.Texture,
	lights: []gltf.Light,
) {
	textures.lights = lights
	for slot in material.present {
		textures.slots[slot] = &material.textures[slot]
	}
	if .Base_Color not_in material.present {
		textures.slots[.Base_Color] = white
	}
	if .Occlusion not_in material.present && material.occlusion_in_metallic_roughness {
		textures.slots[.Occlusion] = &material.textures[.Metallic_Roughness]
	}
	if material.has_environment {
		textures.environment = &material.environment
	}
}

// Environment of an open sky, relative to the repository root. It lights the tests and
// benchmarks too.
ENVIRONMENT_PATH :: "assets/textures/pbr_env.ibl"

// Caller-owned state of one glTF frame.
Frame :: struct {
	submeshes:       ^[dynamic]gltf.Submesh,
	white:           ^texture.Texture,
	lights:          []gltf.Light,
	renderer:        ^tiled.Renderer,
	environment:     ^environments.Ibl, // nil = flat ambient
	// Where the model blocks reflections of the environment; nil or empty = nowhere.
	openness:        ^openness.Volume,
	soft_shadows:    bool, // filtered shadows fitted to the scene
	variant_index:   int,
	anim_time:       f32,
	anim_index:      int,
	// The caller has drawn a backdrop and cleared depth, so keep the frame.
	keep_backdrop:   bool,
	// Drawn where no solid surface hides it, in place of clearing; nil = none.
	scenery:         ^backdrop.Scenery,
	// Keeps the scenery of a view that is drawn more than once; nil = drawn anew.
	scenery_cache:   ^backdrop.Cache,
	clay:            bool, // plain white surfaces, to show lighting on its own
	// Shown in place of every base colour, cut-out materials aside.
	base_override:   ^texture.Texture,
	// Drawn in place of every material, cut-outs aside, and what its tiling comes to in
	// the texture coordinates of each submesh.
	material:        ^materials.Loaded,
	repeats:         []f32,
	// Reach of the ambient occlusion in world units; 0 leaves it out. Needs an
	// HDR frame.
	ao_radius:       f32,
	debug_view:      tiled.Debug_View, // .None shades normally
	// Simplified meshes by submesh, nil = none, and how many pixels one may stray
	// from the full mesh; 0 draws the full ones.
	lods:            []lod.Chain,
	lod_pixels:      f32,
	// Smooth surfaces whose neighbouring pixels differ by at most this share of
	// their brightness are shaded at a lower rate in an HDR frame; 0 shades all.
	coarse_contrast: f32,
	// Solid surfaces of an HDR frame that differ from the last frame by at most this
	// share of their brightness keep their colour from there; 0 shades all. Only the
	// camera may have changed since, or call tiled.forget_history first.
	reuse_contrast:  f32,
}

Frame_Timings :: struct {
	anim_ms:         f64,
	shadow_ms:       f64,
	draw_ms:         f64,
	backdrop_ms:     f64,
	transmissive_ms: f64,
}

@(private = "file")
lap_ms :: proc(tick: ^time.Tick) -> f64 {
	now := time.tick_now()
	elapsed := time.duration_milliseconds(time.tick_diff(tick^, now))
	tick^ = now
	return elapsed
}

// What a submesh is drawn with. False hides it.
@(private = "file")
surface_material :: proc(frame: Frame, index: int) -> (^materials.Loaded, bool) {
	own, shown := gltf.variant_material(&frame.submeshes[index], frame.variant_index)
	if shown && frame.material != nil && own.factors.alpha_mode != .Mask {
		return frame.material, true
	}
	return own, shown
}

// Draws one pass of a frame. Its triangles are only counted if that is logged.
@(private = "file")
draw_pass :: proc(
	name: string,
	fb: ^framebuffer.Framebuffer,
	draws: []tiled.Draw,
	cam: camera.Camera,
	state: ^tiled.State,
	pass: tiled.Pass,
) -> bool {
	if !logs.wanted(.Trace, .Render) {
		return tiled.draw(fb, draws, cam, state, pass)
	}

	start := time.tick_now()
	stats: shade.Stats
	traced := pass
	traced.diagnostics = &stats
	ok := tiled.draw(fb, draws, cam, state, traced)
	source, outside := int(stats.source_triangles), int(stats.frustum_rejected_triangles)
	drawn := int(stats.prepared_triangles)
	logs.trace(
		.Render,
		"%s pass: %d draws, %d triangles, %d outside the view, %d hidden or facing away, %d drawn in %.2f ms",
		name,
		len(draws),
		source,
		outside,
		max(source - outside - drawn, 0),
		drawn,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return ok
}

// Animates, shadows (only when animated; the static map is rendered at load)
// and draws every submesh: opaque and blended, or with transmission present
// opaque, then transmissive against a copy of the frame, then blended.
// `anim_count` is the largest animation count of any rig.
animate :: proc(frame: Frame) -> (anim_count: int, animated: bool) {
	for i in 0 ..< len(frame.submeshes^) {
		sub := &frame.submeshes^[i]
		gltf.apply_animation(sub, frame.anim_time, frame.anim_index)
		for part in sub.parts {
			anim_count = max(anim_count, len(part.rig.anims))
			animated ||= part.rig.has_anim
		}
	}
	return anim_count, animated
}

// The material each submesh shows, resolved once for the whole frame; nil
// where a submesh has none. Also whether any of them transmits light.
resolve_surfaces :: proc(frame: Frame) -> (surfaces: []^materials.Loaded, has_transmissive: bool) {
	surfaces = make([]^materials.Loaded, len(frame.submeshes^), context.temp_allocator)
	for i in 0 ..< len(surfaces) {
		if active, ok := surface_material(frame, i); ok {
			surfaces[i] = active
			has_transmissive ||= active.factors.transmission > 0
		}
	}
	return surfaces, has_transmissive
}

// The opaque and cut-out draws, plus the blended ones that must wait; cut-outs
// follow what is solid, which hides many of them.
collect_draws :: proc(
	frame: Frame,
	cam: camera.Camera,
	height: int,
	surfaces: []^materials.Loaded,
	has_transmissive: bool,
	reuse: f32,
) -> (
	draws: [dynamic]tiled.Draw,
	blended: [dynamic]tiled.Draw,
) {
	occlude := frame.ao_radius > 0
	draws = make([dynamic]tiled.Draw, 0, len(frame.submeshes^), context.temp_allocator)
	blended = make([dynamic]tiled.Draw, context.temp_allocator)
	cutouts := make([dynamic]tiled.Draw, context.temp_allocator)
	for material, i in surfaces {
		if material == nil {
			continue
		}
		if has_transmissive && material.factors.transmission > 0 {
			continue
		}

		late :=
			(has_transmissive || occlude || frame.scenery != nil || reuse > 0) &&
			material.factors.alpha_mode == .Blend
		list := &blended if late else &draws
		if material.factors.alpha_mode == .Mask {
			list = &cutouts
		}
		append(list, submesh_draw(frame, i, material, cam, height))
	}

	append(&draws, ..cutouts[:])
	return draws, blended
}

// Every surface, blended and transmissive ones included, as opaque.
debug_pass :: proc(
	frame: Frame,
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	state: ^tiled.State,
	surfaces: []^materials.Loaded,
) -> bool {
	draws := make([dynamic]tiled.Draw, 0, len(frame.submeshes^), context.temp_allocator)
	for material, i in surfaces {
		if material != nil {
			append(&draws, submesh_draw(frame, i, material, cam, fb.height))
		}
	}
	return tiled.draw_debug(fb, draws[:], cam, state, frame.debug_view)
}

// The transmissive surfaces, lit by the frame captured behind them.
glass_pass :: proc(
	frame: Frame,
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	state: ^tiled.State,
	surfaces: []^materials.Loaded,
) -> bool {
	source, source_ok := post.capture_frame(
		fb,
		&frame.renderer.post,
		&frame.renderer.state.executor,
	)
	if !source_ok {
		logs.warn(
			.Render,
			"glass shows no background: no memory for a copy of %dx%d",
			fb.width,
			fb.height,
		)
	}
	draws := make([dynamic]tiled.Draw, 0, len(frame.submeshes^), context.temp_allocator)
	for material, i in surfaces {
		if material == nil || material.factors.transmission <= 0 {
			continue
		}

		draw := submesh_draw(frame, i, material, cam, fb.height)
		if source_ok {
			draw.textures.background = source
		}
		append(&draws, draw)
	}
	// Without shadows.
	glass := tiled.Pass{.Pbr, false, false, frame.coarse_contrast, 0, nil}
	return draw_pass("glass", fb, draws[:], cam, state, glass)
}

gltf_frame :: proc(
	fb: ^framebuffer.Framebuffer,
	frame: Frame,
	cam: camera.Camera,
	timings: ^Frame_Timings = nil,
) -> (
	anim_count: int,
	ok: bool,
) {
	tick := time.tick_now()
	animated := false
	anim_count, animated = animate(frame)
	if timings != nil {
		timings.anim_ms = lap_ms(&tick)
	}
	if animated &&
	   !gltf_shadows(
			   frame.renderer,
			   frame.submeshes,
			   frame.lights,
			   frame.soft_shadows,
			   frame.variant_index,
		   ) {
		return anim_count, false
	}
	if timings != nil {
		timings.shadow_ms = lap_ms(&tick)
	}

	surfaces, has_transmissive := resolve_surfaces(frame)

	// Blended surfaces must also composite over transmissive ones, over the occlusion
	// and over the scenery, so with any of those they wait for a pass of their own.
	occlude := frame.ao_radius > 0
	reuse := frame.reuse_contrast
	if animated || frame.debug_view != .None {
		reuse = 0
	}
	if reuse == 0 {
		tiled.forget_history(frame.renderer)
	}

	draws, blended := collect_draws(frame, cam, fb.height, surfaces, has_transmissive, reuse)

	state := &frame.renderer.state
	clear_frame := !frame.keep_backdrop && frame.scenery == nil
	if frame.debug_view != .None {
		ok = debug_pass(frame, fb, cam, state, surfaces)
		return anim_count, ok
	}
	if frame.scenery != nil {
		tiled.clear_depth(fb, frame.renderer)
	}

	opaque_ok := draw_pass(
		"opaque",
		fb,
		draws[:],
		cam,
		state,
		{.Pbr, true, clear_frame, frame.coarse_contrast, reuse, nil},
	)
	if !opaque_ok {
		return anim_count, false
	}
	if timings != nil {
		timings.draw_ms = lap_ms(&tick)
	}
	if frame.scenery != nil {
		soft_shadow, _ := state.active.(^shadows.Soft)
		backdrop.draw(
			fb,
			cam,
			&state.executor,
			soft_shadow,
			frame.scenery^,
			true,
			frame.scenery_cache,
		)
	}
	if timings != nil {
		timings.backdrop_ms = lap_ms(&tick)
	}
	// Over the opaque surfaces only, before anything composites onto them.
	if occlude {
		post.ambient_occlusion(
			fb,
			cam,
			&frame.renderer.post,
			&frame.renderer.state.executor,
			frame.ao_radius,
		)
	}
	if timings != nil {
		timings.draw_ms += lap_ms(&tick)
	}
	if has_transmissive && !glass_pass(frame, fb, cam, state, surfaces) {
		return anim_count, false
	}
	blended_pass := tiled.Pass{.Pbr, true, false, frame.coarse_contrast, 0, nil}
	if len(blended) > 0 && !draw_pass("blended", fb, blended[:], cam, state, blended_pass) {
		return anim_count, false
	}
	if timings != nil {
		timings.transmissive_ms = lap_ms(&tick)
	}
	return anim_count, true
}

// What an empty scene frames: a unit box, rather than nothing.
@(private = "file")
EMPTY_FRAME :: camera.Camera {
	position = {0, 0, 3},
	focus    = vmath.Vec3{},
}

frame_mesh :: proc(mesh: ^meshes.Mesh, aspect: f32) -> camera.Camera {
	if len(mesh.positions) == 0 {
		return EMPTY_FRAME
	}
	box := meshes.EMPTY_BOUNDS
	meshes.grow(&box, mesh.positions[:])
	return camera.framed(box.min, box.max, aspect)
}

// The starting camera: the authored one when the file has one, else the
// whole model framed.
authored_camera :: proc(authored: gltf.Authored_Camera) -> camera.Camera {
	return camera.from_forward(
		authored.position,
		authored.forward,
		authored.fov_y,
		authored.near,
		authored.far,
	)
}

initial_camera :: proc(
	submeshes: ^[dynamic]gltf.Submesh,
	authored: gltf.Authored_Camera,
	aspect: f32,
) -> camera.Camera {
	if authored.fov_y > 0 {
		return authored_camera(authored)
	}
	return frame_gltf(submeshes, aspect)
}

frame_gltf :: proc(submeshes: ^[dynamic]gltf.Submesh, aspect: f32) -> camera.Camera {
	box := meshes.EMPTY_BOUNDS
	for i in 0 ..< len(submeshes^) {
		meshes.grow(&box, submeshes^[i].mesh.positions[:])
	}
	if box.min.x > box.max.x {
		return EMPTY_FRAME
	}
	return camera.framed(box.min, box.max, aspect)
}
