package tiled

import "core:math"
import "core:slice"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:vmath"

SCENE_CLEAR_COLOR :: 0xFF101018
SCENE_FOV_Y :: 1.2566371
SCENE_NEAR :: 0.005
SCENE_FAR :: 100

authored_sun :: proc(
	lights: []gltf.Light,
) -> (
	toward: vmath.Vec3,
	radiance: vmath.Vec3,
	found: bool,
) {
	for light in lights {
		if light.kind == .Directional {
			return -light.direction, light.color * light.intensity, true
		}
	}
	return {}, {}, false
}

Pbr_Scene_Textures :: struct {
	base:                  ^texture.Texture2D,
	metallic_roughness:    ^texture.Texture2D,
	normal_map:            ^texture.Texture2D,
	emissive:              ^texture.Texture2D,
	occlusion:             ^texture.Texture2D,
	clearcoat:             ^texture.Texture2D,
	clearcoat_roughness:   ^texture.Texture2D,
	specular:              ^texture.Texture2D,
	specular_color:        ^texture.Texture2D,
	sheen_color:           ^texture.Texture2D,
	sheen_roughness:       ^texture.Texture2D,
	anisotropy:            ^texture.Texture2D,
	iridescence:           ^texture.Texture2D,
	iridescence_thickness: ^texture.Texture2D,
	transmission:          ^texture.Texture2D,
	transmission_factor:   ^texture.Texture2D,
	lights:                []gltf.Light,
	environment:           ^assets.Ibl_Environment,
}

// Validated draw state shared by the serial and tiled scene entries:
// framebuffer cleared, camera and light rig built, shader uniforms filled
// (no shadow map bound yet).
Pbr_Draw_State :: struct {
	shader:                floor.Shader,
	light_view_projection: vmath.Mat4,
}

// Fixed sun light rig (camera-independent): light view-projection matrix
// shared by serial and tiled shadow rendering.
scene_light_view_projection :: proc(sun_toward: vmath.Vec3 = {}) -> vmath.Mat4 {
	sun :=
		vmath.length_squared(sun_toward) > 0 ? vmath.normalize(sun_toward) : vmath.normalize(vmath.Vec3{0, 3, 4})
	light_eye := vmath.Vec3 {
		sun.x * floor.SHADOW_EYE_DISTANCE,
		sun.y * floor.SHADOW_EYE_DISTANCE,
		sun.z * floor.SHADOW_EYE_DISTANCE,
	}

	light_view := vmath.look_at(light_eye, {0, 0, 0}, {0, 1, 0})
	light_projection := vmath.ortho_reverse_z(
		-floor.SHADOW_HALF_EXTENT,
		floor.SHADOW_HALF_EXTENT,
		-floor.SHADOW_HALF_EXTENT,
		floor.SHADOW_HALF_EXTENT,
		floor.SHADOW_NEAR,
		floor.SHADOW_FAR,
	)
	return vmath.mul(light_projection, light_view)
}

pbr_draw_state :: proc(
	fb: ^memory.Framebuffer,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.FREE_LOOK_CAMERA,
	shading: floor.Shading,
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
				   textures.environment.irradiance.color_space != .Encoded_Bytes ||
				   len(textures.environment.specular.levels) == 0 ||
				   textures.environment.specular.color_space != .Encoded_Bytes) {
			return {}, false
		}
	}
	if clear_framebuffer {
		slice.fill(fb.color, SCENE_CLEAR_COLOR)
		memory.framebuffer_clear_hdr(fb, SCENE_CLEAR_COLOR)
		slice.fill(fb.depth, 0)
	}

	// Free-look view: forward from yaw/pitch, camera up flips near vertical.
	cosine_pitch := math.cos(cam.pitch)
	direction := vmath.Vec3 {
		math.sin(cam.yaw) * cosine_pitch,
		math.sin(cam.pitch),
		-math.cos(cam.yaw) * cosine_pitch,
	}

	camera_up: vmath.Vec3 = abs(direction.y) > 0.99 ? {0, 0, 1} : {0, 1, 0}
	view := vmath.look_at(cam.position, cam.position + direction, camera_up)
	aspect := f32(fb.width) / f32(fb.height)
	fov_y := cam.fov_y if cam.fov_y > 0 else SCENE_FOV_Y
	near_plane := cam.near_plane if cam.near_plane > 0 else SCENE_NEAR
	far_plane := cam.far_plane if cam.far_plane > 0 else SCENE_FAR
	projection := vmath.perspective_reverse_z(fov_y, aspect, near_plane, far_plane)
	sun_toward := vmath.normalize(vmath.Vec3{0, 3, 4})
	sun_radiance := vmath.Vec3{floor.SCENE_SUN_SCALE, floor.SCENE_SUN_SCALE, floor.SCENE_SUN_SCALE}
	sun_scale: f32 = floor.SCENE_SUN_SCALE
	punctual: [floor.MAX_PUNCTUAL_LIGHTS]floor.Punctual_Light
	punctual_count := 0
	if len(textures.lights) > 0 {
		if toward, radiance, found := authored_sun(textures.lights); found {
			sun_toward = toward
			sun_radiance = radiance
			sun_scale =
				radiance.x + radiance.y + radiance.z > 0 ? (radiance.x + radiance.y + radiance.z) / 3 : 0
		} else {
			sun_radiance = {}
			sun_scale = 0
		}

		sun_taken := false
		for light in textures.lights {
			if punctual_count >= floor.MAX_PUNCTUAL_LIGHTS {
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
				kind         = floor.Punctual_Kind(light.kind),
			}
			punctual_count += 1
		}
	}

	sun := sun_toward
	state.light_view_projection = scene_light_view_projection(sun_toward)
	state.shader = floor.Shader {
		model_view_projection         = vmath.mul(projection, view),
		light_view_projection         = state.light_view_projection,
		texture                       = textures.base,
		sun_direction                 = sun,
		ambient                       = floor.SCENE_AMBIENT,
		sun_scale                     = sun_scale,
		sun_radiance                  = sun_radiance,
		punctual                      = punctual,
		punctual_count                = punctual_count,
		shadow_bias                   = floor.SHADOW_BIAS,
		shadow_slope                  = floor.SHADOW_SLOPE,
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
		transmission_texture          = textures.transmission,
		transmission_factor_texture   = textures.transmission_factor,
		environment                   = textures.environment,
		eye_position                  = cam.position,
	}
	return state, true
}
