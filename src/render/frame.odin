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
import "src:pbr"
import "src:shade"
import "src:shadow"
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
	if material.has_base_color_texture {
		textures.base = &material.base_color_texture
	} else {
		textures.base = white
	}
	if material.has_metallic_roughness_texture {
		textures.metallic_roughness = &material.metallic_roughness_texture
	}
	if material.has_normal_map_texture {
		textures.normal_map = &material.normal_map_texture
	}
	if material.has_emissive_texture {
		textures.emissive = &material.emissive_texture
	}
	if material.has_occlusion_texture {
		textures.occlusion = &material.occlusion_texture
	} else if material.occlusion_in_metallic_roughness {
		textures.occlusion = &material.metallic_roughness_texture
	}
	if material.has_clearcoat_texture {
		textures.clearcoat = &material.clearcoat_texture
	}
	if material.has_clearcoat_roughness_texture {
		textures.clearcoat_roughness = &material.clearcoat_roughness_texture
	}
	if material.has_specular_texture {
		textures.specular = &material.specular_texture
	}
	if material.has_specular_color_texture {
		textures.specular_color = &material.specular_color_texture
	}
	if material.has_retroreflection_texture {
		textures.retroreflection = &material.retroreflection_texture
	}
	if material.has_sheen_color_texture {
		textures.sheen_color = &material.sheen_color_texture
	}
	if material.has_sheen_roughness_texture {
		textures.sheen_roughness = &material.sheen_roughness_texture
	}
	if material.has_anisotropy_texture {
		textures.anisotropy = &material.anisotropy_texture
	}
	if material.has_iridescence_texture {
		textures.iridescence = &material.iridescence_texture
	}
	if material.has_iridescence_thickness_texture {
		textures.iridescence_thickness = &material.iridescence_thickness_texture
	}
	if material.has_thickness_texture {
		textures.thickness = &material.thickness_texture
	}
	if material.has_transmission_texture {
		textures.transmission_factor = &material.transmission_texture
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

@(private = "file")
submesh_draw :: proc(
	frame: Frame,
	index: int,
	material: ^materials.Loaded,
	cam: camera.Camera,
	height: int,
) -> tiled.Draw {
	mesh := &frame.submeshes[index].mesh
	draw := tiled.Draw {
		mesh     = mesh,
		material = material.factors,
	}
	if frame.lod_pixels > 0 && index < len(frame.lods) {
		if level := lod.select(&frame.lods[index], cam, height, frame.lod_pixels); level != nil {
			// The same vertices, fewer triangles.
			simplified := new_clone(mesh^, context.temp_allocator)
			simplified.indices = level.indices
			draw.mesh = simplified
		}
	}

	bind_submesh_textures(material, &draw.textures, frame.white, frame.lights)
	if material == frame.material && material != nil {
		own, _ := gltf.variant_material(&frame.submeshes[index], frame.variant_index)
		draw.material.double_sided = own.factors.double_sided
		if len(mesh.tangents) != len(mesh.positions) {
			draw.textures.normal_map = nil
		}
		if material.tiling > 0 && index < len(frame.repeats) {
			scale := material.tiling * frame.repeats[index]
			tiled_uv := pbr.Uv_Transform {
				scale = {scale, scale},
			}

			draw.material.base_transform = tiled_uv
			draw.material.mr_transform = tiled_uv
			draw.material.normal_transform = tiled_uv
			draw.material.occlusion_transform = tiled_uv
		}
	}
	// A cut-out keeps its own picture, whose alpha is its shape.
	if frame.base_override != nil && material.factors.alpha_mode != .Mask {
		draw.textures.base = frame.base_override
		draw.material.base_color = {1, 1, 1}
	}
	if frame.clay {
		clay := pbr.material_default()
		clay.perceptual_roughness = 0.55
		clay.base_color = {0.72, 0.72, 0.74}
		clay.double_sided = material.factors.double_sided
		draw.material = clay
		draw.textures = {
			base       = frame.white,
			normal_map = draw.textures.normal_map,
			occlusion  = draw.textures.occlusion,
			lights     = frame.lights,
		}
	}
	if frame.environment != nil {
		draw.textures.environment = frame.environment
		if frame.openness != nil && len(frame.openness.cells) > 0 {
			draw.textures.openness = frame.openness
		}
		draw.material.env_specular_scale = 1
	}
	return draw
}

// Renders the shadow map of a glTF scene, which stays valid until a submesh
// moves.
gltf_shadows :: proc(
	renderer: ^tiled.Renderer,
	submeshes: ^[dynamic]gltf.Submesh,
	lights: []gltf.Light,
	soft: bool,
	variant_index := -1,
) -> bool {
	start := time.tick_now()
	sun, _ := tiled.authored_sun(lights)
	sun_toward := -sun.direction
	ok: bool
	if soft {
		casters := tiled.submesh_casters(submeshes, variant_index)
		ok = tiled.soft_shadow_map(&renderer.state, sun_toward, casters, sun.size)
	} else {
		ok = tiled.shadow_map_submeshes(
			&renderer.state,
			shadow.light_view_projection(sun_toward),
			submeshes,
			variant_index,
		)
	}
	if ok {
		log_shadows(submeshes[:], soft, sun_toward, start)
	}
	return ok
}

// At Trace if anything is animated, as it is then drawn for every frame.
@(private = "file")
log_shadows :: proc(submeshes: []gltf.Submesh, soft: bool, sun: vmath.Vec3, start: time.Tick) {
	level := logs.Level.Debug
	search: for sub in submeshes {
		for part in sub.parts {
			if part.rig.has_anim {
				level = .Trace
				break search
			}
		}
	}

	FORMAT :: "shadow map drawn for %d meshes, %s, sun toward %.2f %.2f %.2f, %.1f ms"
	kind := "soft" if soft else "hard"
	ms := time.duration_milliseconds(time.tick_since(start))
	if level == .Trace {
		logs.trace(.Shadow, FORMAT, len(submeshes), kind, sun.x, sun.y, sun.z, ms)
	} else {
		logs.debug(.Shadow, FORMAT, len(submeshes), kind, sun.x, sun.y, sun.z, ms)
	}
}

// Draws one pass of a frame. Its triangles are only counted if that is logged.
@(private = "file")
draw_pass :: proc(
	name: string,
	fb: ^framebuffer.Framebuffer,
	draws: []tiled.Draw,
	cam: camera.Camera,
	state: ^tiled.State,
	shadows, clear_frame: bool,
) -> bool {
	if !logs.wanted(.Trace, .Render) {
		return tiled.draw(fb, draws, cam, state, shadows, .Pbr, clear_frame)
	}

	start := time.tick_now()
	stats: shade.Stats
	ok := tiled.draw(fb, draws, cam, state, shadows, .Pbr, clear_frame, &stats)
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
	for i in 0 ..< len(frame.submeshes^) {
		sub := &frame.submeshes^[i]
		gltf.apply_animation(sub, frame.anim_time, frame.anim_index)
		for part in sub.parts {
			anim_count = max(anim_count, len(part.rig.anims))
			animated ||= part.rig.has_anim
		}
	}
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

	draws := make([dynamic]tiled.Draw, 0, len(frame.submeshes^), context.temp_allocator)
	has_transmissive := false
	for i in 0 ..< len(frame.submeshes^) {
		active, active_ok := surface_material(frame, i)
		if active_ok && active.factors.transmission > 0 {
			has_transmissive = true
			break
		}
	}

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

	blended := make([dynamic]tiled.Draw, context.temp_allocator)
	// Cut-outs come after what is solid, which hides many of them: testing their alpha
	// is slow.
	cutouts := make([dynamic]tiled.Draw, context.temp_allocator)
	for i in 0 ..< len(frame.submeshes^) {
		active_material, active_ok := surface_material(frame, i)
		if !active_ok {
			continue
		}
		if has_transmissive && active_material.factors.transmission > 0 {
			continue
		}

		late :=
			(has_transmissive || occlude || frame.scenery != nil || reuse > 0) &&
			active_material.factors.alpha_mode == .Blend
		list := &blended if late else &draws
		if active_material.factors.alpha_mode == .Mask {
			list = &cutouts
		}
		append(list, submesh_draw(frame, i, active_material, cam, fb.height))
	}

	append(&draws, ..cutouts[:])
	state := &frame.renderer.state
	state.coarse_contrast = frame.coarse_contrast
	clear_frame := !frame.keep_backdrop && frame.scenery == nil
	if frame.debug_view != .None {
		// Every surface, blended and transmissive ones included, as opaque.
		clear(&draws)
		for i in 0 ..< len(frame.submeshes^) {
			if material, found := surface_material(frame, i); found {
				append(&draws, submesh_draw(frame, i, material, cam, fb.height))
			}
		}

		ok = tiled.draw_debug(fb, draws[:], cam, state, frame.debug_view)
		return anim_count, ok
	}
	if frame.scenery != nil {
		tiled.clear_depth(fb, frame.renderer)
	}

	state.reuse_contrast = reuse
	opaque_ok := draw_pass("opaque", fb, draws[:], cam, state, true, clear_frame)
	state.reuse_contrast = 0
	if !opaque_ok {
		return anim_count, false
	}
	if timings != nil {
		timings.draw_ms = lap_ms(&tick)
	}
	if frame.scenery != nil {
		backdrop.draw(fb, cam, frame.renderer, frame.scenery^, true, frame.scenery_cache)
	}
	if timings != nil {
		timings.backdrop_ms = lap_ms(&tick)
	}
	// Over the opaque surfaces only, before anything composites onto them.
	if occlude {
		tiled.ambient_occlusion(fb, cam, frame.renderer, frame.ao_radius)
	}
	if timings != nil {
		timings.draw_ms += lap_ms(&tick)
	}
	if has_transmissive {
		source, source_ok := tiled.capture_frame(frame.renderer, fb)
		if !source_ok {
			logs.warn(
				.Render,
				"glass shows no background: no memory for a copy of %dx%d",
				fb.width,
				fb.height,
			)
		}
		clear(&draws)
		for i in 0 ..< len(frame.submeshes^) {
			active_material, active_ok := surface_material(frame, i)
			if !active_ok || active_material.factors.transmission <= 0 {
				continue
			}

			draw := submesh_draw(frame, i, active_material, cam, fb.height)
			if source_ok {
				draw.textures.transmission = source
			}
			append(&draws, draw)
		}
		// Without shadows.
		if !draw_pass("glass", fb, draws[:], cam, state, false, false) {
			return anim_count, false
		}
	}
	if len(blended) > 0 && !draw_pass("blended", fb, blended[:], cam, state, true, false) {
		return anim_count, false
	}
	if timings != nil {
		timings.transmissive_ms = lap_ms(&tick)
	}
	return anim_count, true
}

// Renders the OBJ scene's shadow map, which stays valid while the mesh and the
// fixed sun do not change.
obj_prepare :: proc(renderer: ^tiled.Renderer, mesh: ^meshes.Mesh, soft: bool) -> bool {
	if soft {
		casters := [1]tiled.Shadow_Caster{{mesh = mesh}}
		return tiled.soft_shadow_map(&renderer.state, {}, casters[:])
	}
	return tiled.shadow_map(
		&renderer.state.shadow_map,
		shadow.light_view_projection(),
		mesh,
		&renderer.state,
	)
}

// Draws the OBJ scene with the shadow map from obj_prepare.
obj_frame :: proc(
	fb: ^framebuffer.Framebuffer,
	mesh: ^meshes.Mesh,
	tex: ^texture.Texture,
	renderer: ^tiled.Renderer,
	cam: camera.Camera,
) -> bool {
	textures := tiled.Pbr_Scene_Textures {
		base = tex,
	}
	return tiled.draw_mesh(
		fb,
		mesh,
		&textures,
		{},
		cam,
		&renderer.state,
		true,
		.Diffuse,
		shadows_pre_rendered = true,
	)
}
