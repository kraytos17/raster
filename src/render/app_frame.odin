package render

import "core:time"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/tiled"

bind_submesh_textures :: proc(
	material: ^assets.Loaded_Pbr_Material,
	textures: ^tiled.Pbr_Scene_Textures,
	white: ^texture.Texture2D,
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
	if material.has_transmission_texture {
		textures.transmission_factor = &material.transmission_texture
	}
	if material.has_environment {
		textures.environment = &material.environment
	}
}

// Environment that lights glTF scenes, relative to the repository root.
ENVIRONMENT_PATH :: "assets/textures/pbr_env.ibl"

// Caller-owned state of one glTF frame.
Gltf_Frame :: struct {
	submeshes:     ^[dynamic]gltf.Submesh,
	white:         ^texture.Texture2D,
	lights:        []gltf.Light,
	renderer:      ^tiled.Tile_Renderer,
	environment:   ^assets.Ibl_Environment, // nil = flat ambient
	soft_shadows:  bool, // filtered shadows fitted to the scene
	variant_index: int,
	anim_time:     f32,
	anim_index:    int,
	// The caller has drawn a backdrop and cleared depth, so keep the frame.
	keep_backdrop: bool,
	clay:          bool, // plain white surfaces, to show lighting on its own
	debug_view:    tiled.Debug_View, // .None shades normally
}

Frame_Timings :: struct {
	anim_ms:         f64,
	shadow_ms:       f64,
	draw_ms:         f64,
	transmissive_ms: f64,
}

@(private = "file")
lap_ms :: proc(tick: ^time.Tick) -> f64 {
	now := time.tick_now()
	elapsed := time.duration_milliseconds(time.tick_diff(tick^, now))
	tick^ = now
	return elapsed
}

@(private = "file")
submesh_draw :: proc(
	frame: Gltf_Frame,
	sub: ^gltf.Submesh,
	material: ^assets.Loaded_Pbr_Material,
) -> tiled.Frame_Draw {
	draw := tiled.Frame_Draw {
		mesh     = &sub.mesh,
		material = material.factors,
	}

	bind_submesh_textures(material, &draw.textures, frame.white, frame.lights)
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
		draw.material.env_specular_scale = 1
	}
	return draw
}

// Renders the shadow map of a glTF scene, which stays valid until a submesh
// moves.
gltf_scene_shadows :: proc(
	renderer: ^tiled.Tile_Renderer,
	submeshes: ^[dynamic]gltf.Submesh,
	lights: []gltf.Light,
	soft: bool,
) -> bool {
	sun_toward, _, _ := tiled.authored_sun(lights)
	if soft {
		casters := tiled.submesh_casters(submeshes)
		return tiled.soft_shadow_map_tiled(&renderer.state, sun_toward, casters)
	}
	return tiled.shadow_map_tiled_multi(
		&renderer.state,
		tiled.scene_light_view_projection(sun_toward),
		submeshes,
	)
}

// Animates, shadows (only when animated; the static map is rendered at load)
// and draws every submesh: opaque, then blended, then transmissive against a
// copy of the frame. `anim_count` is the largest animation count of any rig.
render_gltf_frame :: proc(
	fb: ^memory.Framebuffer,
	frame: Gltf_Frame,
	cam: camera.FREE_LOOK_CAMERA,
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
	   !gltf_scene_shadows(frame.renderer, frame.submeshes, frame.lights, frame.soft_shadows) {
		return anim_count, false
	}
	if timings != nil {
		timings.shadow_ms = lap_ms(&tick)
	}

	draws := make([dynamic]tiled.Frame_Draw, 0, len(frame.submeshes^), context.temp_allocator)
	has_transmissive := false
	for i in 0 ..< len(frame.submeshes^) {
		active, active_ok := gltf.submesh_variant_material(
			&frame.submeshes^[i],
			frame.variant_index,
		)
		if active_ok && active.factors.transmission > 0 {
			has_transmissive = true
			break
		}
	}
	for pass in 0 ..< 2 {
		for i in 0 ..< len(frame.submeshes^) {
			sub := &frame.submeshes^[i]
			active_material, active_ok := gltf.submesh_variant_material(sub, frame.variant_index)
			if !active_ok {
				continue
			}
			if has_transmissive && active_material.factors.transmission > 0 {
				continue
			}

			is_blend := active_material.factors.alpha_mode == .Blend
			if (pass == 1) != is_blend {
				continue
			}
			append(&draws, submesh_draw(frame, sub, active_material))
		}
	}

	state := &frame.renderer.state
	clear_frame := !frame.keep_backdrop
	if frame.debug_view != .None {
		// Every surface, blended and transmissive ones included, as opaque.
		clear(&draws)
		for i in 0 ..< len(frame.submeshes^) {
			sub := &frame.submeshes^[i]
			if material, found := gltf.submesh_variant_material(sub, frame.variant_index); found {
				append(&draws, submesh_draw(frame, sub, material))
			}
		}

		ok = tiled.debug_view_draws(fb, draws[:], cam, state, frame.debug_view)
		return anim_count, ok
	}
	if !tiled.scene_tiled_draws(fb, draws[:], cam, state, true, .Pbr, clear_frame) {
		return anim_count, false
	}
	if timings != nil {
		timings.draw_ms = lap_ms(&tick)
	}
	if has_transmissive {
		trans_tex, trans_ok := make_transmission_texture(fb)
		defer if trans_ok {
			texture.destroy(&trans_tex)
		}

		clear(&draws)
		for i in 0 ..< len(frame.submeshes^) {
			sub := &frame.submeshes^[i]
			active_material, active_ok := gltf.submesh_variant_material(sub, frame.variant_index)
			if !active_ok || active_material.factors.transmission <= 0 {
				continue
			}

			draw := submesh_draw(frame, sub, active_material)
			if trans_ok {
				draw.textures.transmission = (^texture.Texture2D)(rawptr(&trans_tex))
			}
			append(&draws, draw)
		}

		// Transmissive surfaces composite forward, without shadows.
		deferred := state.use_deferred_shading
		state.use_deferred_shading = false
		drawn := tiled.scene_tiled_draws(fb, draws[:], cam, state, false, .Pbr, false)
		state.use_deferred_shading = deferred
		if !drawn {
			return anim_count, false
		}
	}
	if timings != nil {
		timings.transmissive_ms = lap_ms(&tick)
	}
	return anim_count, true
}

// Renders the OBJ scene's shadow map, which stays valid while the mesh and the
// fixed sun do not change.
obj_scene_prepare :: proc(renderer: ^tiled.Tile_Renderer, mesh: ^assets.Mesh, soft: bool) -> bool {
	if soft {
		casters := [1]tiled.Shadow_Caster{{mesh = mesh}}
		return tiled.soft_shadow_map_tiled(&renderer.state, {}, casters[:])
	}
	return tiled.shadow_map_tiled(
		&renderer.state.shadow_map,
		tiled.scene_light_view_projection(),
		mesh,
		&renderer.state,
	)
}

// Draws the OBJ scene with the shadow map from obj_scene_prepare.
render_obj_frame :: proc(
	fb: ^memory.Framebuffer,
	mesh: ^assets.Mesh,
	tex: ^texture.Texture2D,
	renderer: ^tiled.Tile_Renderer,
	cam: camera.FREE_LOOK_CAMERA,
) -> bool {
	textures := tiled.Pbr_Scene_Textures {
		base = tex,
	}
	return tiled.scene_tiled(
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
