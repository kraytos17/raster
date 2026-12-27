package tiled

import "core:math"
import "core:slice"
import "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:pbr"
import "src:shade"
import "src:shadow"
import "src:texture"
import "src:vmath"

SCENE_CLEAR_COLOR :: 0xFF101018

// The first directional light, which is the one that casts shadows.
authored_sun :: proc(lights: []gltf.Light) -> (sun: gltf.Light, found: bool) {
	for light in lights {
		if light.kind == .Directional {
			return light, true
		}
	}
	return {}, false
}

Pbr_Scene_Textures :: struct {
	base:                  ^texture.Texture,
	metallic_roughness:    ^texture.Texture,
	normal_map:            ^texture.Texture,
	emissive:              ^texture.Texture,
	occlusion:             ^texture.Texture,
	clearcoat:             ^texture.Texture,
	clearcoat_roughness:   ^texture.Texture,
	specular:              ^texture.Texture,
	specular_color:        ^texture.Texture,
	sheen_color:           ^texture.Texture,
	sheen_roughness:       ^texture.Texture,
	anisotropy:            ^texture.Texture,
	iridescence:           ^texture.Texture,
	iridescence_thickness: ^texture.Texture,
	thickness:             ^texture.Texture,
	transmission:          ^texture.Texture,
	transmission_factor:   ^texture.Texture,
	lights:                []gltf.Light,
	environment:           ^environments.Ibl,
}

// Validated draw state shared by the serial and tiled scene entries:
// framebuffer cleared, camera and light rig built, shader uniforms filled
// (no shadow map bound yet).
Pbr_Draw_State :: struct {
	shader:                shade.Shader,
	light_view_projection: vmath.Mat4,
}

// Fixed sun light rig (camera-independent): light view-projection matrix
// shared by serial and tiled shadow rendering.
scene_light_view_projection :: proc(sun_toward: vmath.Vec3 = {}) -> vmath.Mat4 {
	sun :=
		vmath.length_squared(sun_toward) > 0 ? vmath.normalize(sun_toward) : vmath.normalize(vmath.Vec3{0, 3, 4})
	light_eye := vmath.Vec3 {
		sun.x * shadow.EYE_DISTANCE,
		sun.y * shadow.EYE_DISTANCE,
		sun.z * shadow.EYE_DISTANCE,
	}

	light_view := vmath.look_at(light_eye, {0, 0, 0}, {0, 1, 0})
	light_projection := vmath.ortho_reverse_z(
		-shadow.HALF_EXTENT,
		shadow.HALF_EXTENT,
		-shadow.HALF_EXTENT,
		shadow.HALF_EXTENT,
		shadow.NEAR,
		shadow.FAR,
	)
	return vmath.mul(light_projection, light_view)
}

pbr_draw_state :: proc(
	fb: ^framebuffer.Framebuffer,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.Camera,
	shading: shade.Shading,
	clear_framebuffer := true,
) -> (
	state: Pbr_Draw_State,
	ok: bool,
) {
	if shading == .Pbr {
		if len(textures.base.levels) == 0 || textures.base.color_space != .Srgb {
			return {}, false
		}
		if textures.metallic_roughness != nil &&
		   (len(textures.metallic_roughness.levels) == 0 ||
				   textures.metallic_roughness.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.normal_map != nil &&
		   (len(textures.normal_map.levels) == 0 ||
				   textures.normal_map.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.emissive != nil &&
		   (len(textures.emissive.levels) == 0 || textures.emissive.color_space != .Srgb) {
			return {}, false
		}
		if textures.occlusion != nil &&
		   (len(textures.occlusion.levels) == 0 ||
				   textures.occlusion.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.clearcoat != nil &&
		   (len(textures.clearcoat.levels) == 0 ||
				   textures.clearcoat.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.clearcoat_roughness != nil &&
		   (len(textures.clearcoat_roughness.levels) == 0 ||
				   textures.clearcoat_roughness.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.specular != nil &&
		   (len(textures.specular.levels) == 0 ||
				   textures.specular.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.specular_color != nil &&
		   (len(textures.specular_color.levels) == 0 ||
				   textures.specular_color.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.sheen_color != nil &&
		   (len(textures.sheen_color.levels) == 0 ||
				   textures.sheen_color.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.sheen_roughness != nil &&
		   (len(textures.sheen_roughness.levels) == 0 ||
				   textures.sheen_roughness.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.anisotropy != nil &&
		   (len(textures.anisotropy.levels) == 0 ||
				   textures.anisotropy.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.iridescence != nil &&
		   (len(textures.iridescence.levels) == 0 ||
				   textures.iridescence.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.iridescence_thickness != nil &&
		   (len(textures.iridescence_thickness.levels) == 0 ||
				   textures.iridescence_thickness.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.thickness != nil &&
		   (len(textures.thickness.levels) == 0 ||
				   textures.thickness.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.transmission != nil &&
		   (len(textures.transmission.levels) == 0 ||
				   textures.transmission.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.transmission_factor != nil &&
		   (len(textures.transmission_factor.levels) == 0 ||
				   textures.transmission_factor.color_space != .Encoded_Bytes) {
			return {}, false
		}
		if textures.environment != nil &&
		   (len(textures.environment.irradiance.levels) == 0 ||
				   len(textures.environment.specular.levels) == 0) {
			return {}, false
		}
	}
	if clear_framebuffer {
		slice.fill(fb.color, SCENE_CLEAR_COLOR)
		framebuffer.clear_hdr(fb, SCENE_CLEAR_COLOR)
		slice.fill(fb.depth, 0)
	}

	direction, camera_up := camera.direction(cam)
	view := vmath.look_at(cam.position, cam.position + direction, camera_up)
	aspect := f32(fb.width) / f32(fb.height)
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	near_plane := cam.near_plane if cam.near_plane > 0 else camera.DEFAULT_NEAR
	far_plane := cam.far_plane if cam.far_plane > 0 else camera.DEFAULT_FAR
	projection := vmath.perspective_reverse_z(fov_y, aspect, near_plane, far_plane)

	// Clip w is -z, so these terms shift the picture by whole units of it.
	projection[2][0] -= cam.jitter.x * 2 / f32(fb.width)
	projection[2][1] += cam.jitter.y * 2 / f32(fb.height)
	sun_toward := vmath.normalize(vmath.Vec3{0, 3, 4})
	sun_radiance := vmath.Vec3{shade.SCENE_SUN_SCALE, shade.SCENE_SUN_SCALE, shade.SCENE_SUN_SCALE}
	sun_scale: f32 = shade.SCENE_SUN_SCALE
	sun_gloss: f32 = 1
	punctual: [shade.MAX_PUNCTUAL_LIGHTS]shade.Punctual_Light
	punctual_count := 0
	if len(textures.lights) > 0 {
		if light, found := authored_sun(textures.lights); found {
			radiance := light.color * light.intensity
			sun_toward = -light.direction
			sun_radiance = radiance
			sun_gloss = 0 if light.reflected else 1
			sun_scale =
				radiance.x + radiance.y + radiance.z > 0 ? (radiance.x + radiance.y + radiance.z) / 3 : 0
		} else {
			sun_radiance = {}
			sun_scale = 0
		}

		sun_taken := false
		for light in textures.lights {
			if punctual_count >= shade.MAX_PUNCTUAL_LIGHTS {
				break
			}
			if light.kind == .Directional {
				if !sun_taken {
					sun_taken = true
					continue
				}
			}
			punctual[punctual_count] = {
				radiance     = light.color * light.intensity,
				position     = light.position,
				direction    = light.direction,
				range        = light.range,
				inner_cosine = light.kind == .Spot ? math.cos(light.inner_cone) : 0,
				outer_cosine = light.kind == .Spot ? math.cos(light.outer_cone) : 0,
				kind         = shade.Punctual_Kind(light.kind),
			}
			punctual_count += 1
		}
	}

	sun := sun_toward
	state.light_view_projection = scene_light_view_projection(sun_toward)
	state.shader = shade.Shader {
		model_view_projection         = vmath.mul(projection, view),
		light_view_projection         = state.light_view_projection,
		texture                       = textures.base,
		sun_direction                 = sun,
		ambient                       = shade.SCENE_AMBIENT,
		sun_scale                     = sun_scale,
		sun_radiance                  = sun_radiance,
		sun_gloss                     = sun_gloss,
		punctual                      = punctual,
		punctual_count                = punctual_count,
		shadow_bias                   = shadow.BIAS,
		shadow_slope                  = shadow.SLOPE,
		shading                       = shading,
		material                      = material,
		metallic_roughness_texture    = textures.metallic_roughness,
		normal_map                    = textures.normal_map,
		emissive_texture              = textures.emissive,
		occlusion_texture             = textures.occlusion,
		clearcoat_texture             = textures.clearcoat,
		clearcoat_roughness_texture   = textures.clearcoat_roughness,
		specular_texture              = textures.specular,
		specular_color_texture        = textures.specular_color,
		sheen_color_texture           = textures.sheen_color,
		sheen_roughness_texture       = textures.sheen_roughness,
		anisotropy_texture            = textures.anisotropy,
		iridescence_texture           = textures.iridescence,
		iridescence_thickness_texture = textures.iridescence_thickness,
		thickness_texture             = textures.thickness,
		transmission_texture          = textures.transmission,
		transmission_factor_texture   = textures.transmission_factor,
		environment                   = textures.environment,
		eye_position                  = cam.position,
	}
	return state, true
}
