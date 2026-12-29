package tiled

import "core:math"
import "src:camera"
import environments "src:environment"
import "src:gltf"
import "src:logs"
import materials "src:material"
import "src:openness"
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
	slots:       [pbr.Texture_Slot]^texture.Texture,
	background:  ^texture.Texture, // captured frame behind transmissive surfaces
	lights:      []gltf.Light,
	environment: ^environments.Ibl,
	openness:    ^openness.Volume, // nil = nothing blocks reflections
}

// Whether `tex` can be sampled as a texture of `space`; none always can.
@(private = "file")
usable :: proc(tex: ^texture.Texture, space: texture.Color_Space, name: string) -> bool {
	if tex == nil || len(tex.levels) > 0 && tex.color_space == space {
		return true
	}

	logs.error(
		.Render,
		"%s texture cannot be drawn with: %d levels, stored as %v, needs %v",
		name,
		len(tex.levels),
		tex.color_space,
		space,
	)
	return false
}

// Whether the scene textures can be sampled as `shading` needs them: PBR
// slots in their slot colour spaces, and an environment with both maps.
validate_textures :: proc(textures: ^Pbr_Scene_Textures, shading: shade.Shading) -> bool {
	if shading != .Pbr {
		return true
	}
	for slot in pbr.Texture_Slot {
		usable(textures.slots[slot], materials.slot_space[slot], materials.slot_name[slot]) or_return
	}

	usable(textures.background, .Encoded_Bytes, "background") or_return
	if environment := textures.environment; environment != nil {
		irradiance := len(environment.irradiance.levels)
		reflections := len(environment.specular.levels)
		if irradiance == 0 || reflections == 0 {
			logs.error(
				.Render,
				"environment has %d levels of irradiance and %d of reflections, both need at least 1",
				irradiance,
				reflections,
			)
			return false
		}
	}
	return true
}

// The camera's model-view-projection for a framebuffer of the given size,
// with the sub-pixel jitter the temporal renderer asks for.
view_projection :: proc(width, height: int, cam: camera.Camera) -> vmath.Mat4 {
	direction, camera_up := camera.direction(cam)
	view := vmath.look_at(cam.position, cam.position + direction, camera_up)
	aspect := f32(width) / f32(height)
	fov_y, near_plane, far_plane := camera.lens(cam)
	projection := vmath.perspective_reverse_z(fov_y, aspect, near_plane, far_plane)

	// Clip w is -z, so these terms shift the picture by whole units of it.
	projection[2][0] -= cam.jitter.x * 2 / f32(width)
	projection[2][1] += cam.jitter.y * 2 / f32(height)
	return vmath.mul(projection, view)
}

@(private)
Light_Rig :: struct {
	sun_direction:         vmath.Vec3, // toward the sun, for shading
	sun_radiance:          vmath.Vec3,
	sun_scale:             f32,
	sun_gloss:             f32, // 1, or 0 for a sun without highlights
	light_view_projection: vmath.Mat4,
	punctual:              [dynamic; shade.MAX_PUNCTUAL_LIGHTS]shade.Punctual_Light,
}

// The scene's lights: the first directional is the sun, the rest punctual.
light_rig :: proc(textures: ^Pbr_Scene_Textures) -> Light_Rig {
	rig: Light_Rig
	sun_toward := vmath.normalize(shadow.DEFAULT_SUN_TOWARD)
	rig.sun_radiance = {shade.SCENE_SUN_SCALE, shade.SCENE_SUN_SCALE, shade.SCENE_SUN_SCALE}
	rig.sun_scale = shade.SCENE_SUN_SCALE
	rig.sun_gloss = 1
	if len(textures.lights) > 0 {
		if light, found := authored_sun(textures.lights); found {
			radiance := light.color * light.intensity
			sun_toward = -light.direction
			rig.sun_radiance = radiance
			rig.sun_gloss = 0 if light.reflected else 1
			rig.sun_scale =
				radiance.x + radiance.y + radiance.z > 0 ? (radiance.x + radiance.y + radiance.z) / 3 : 0
		} else {
			rig.sun_radiance = {}
			rig.sun_scale = 0
		}

		sun_taken := false
		dropped := false
		for light in textures.lights {
			if light.kind == .Directional {
				if !sun_taken {
					sun_taken = true
					continue
				}
			}
			if len(rig.punctual) >= shade.MAX_PUNCTUAL_LIGHTS {
				if !dropped {
					dropped = true
					logs.error(.Render, "more than %d punctual lights; the rest are dropped", shade.MAX_PUNCTUAL_LIGHTS)
				}
				continue
			}
			append(
				&rig.punctual,
				shade.Punctual_Light {
					radiance     = light.color * light.intensity,
					position     = light.position,
					direction    = light.direction,
					range        = light.range,
					inner_cosine = light.kind == .Spot ? math.cos(light.inner_cone) : 0,
					outer_cosine = light.kind == .Spot ? math.cos(light.outer_cone) : 0,
					kind         = light.kind,
				},
			)
		}
	}
	rig.sun_direction = sun_toward
	rig.light_view_projection = shadow.light_view_projection(sun_toward)
	return rig
}

// The shader uniforms of one draw, validated. No shadow map bound yet, and
// nothing cleared: clearing is the caller's, after validation.
pbr_shader :: proc(
	width, height: int,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.Camera,
	shading: shade.Shading,
) -> (
	shader: shade.Shader,
	ok: bool,
) {
	validate_textures(textures, shading) or_return
	rig := light_rig(textures)
	return shade.Shader {
			model_view_projection = view_projection(width, height, cam),
			light_view_projection = rig.light_view_projection,
			textures              = textures.slots,
			background            = textures.background,
			sun_direction         = rig.sun_direction,
			ambient               = shade.SCENE_AMBIENT,
			sun_scale             = rig.sun_scale,
			sun_radiance          = rig.sun_radiance,
			sun_gloss             = rig.sun_gloss,
			punctual              = rig.punctual,
			shadow_bias           = shadow.BIAS,
			shadow_slope          = shadow.SLOPE,
			shading               = shading,
			material              = material,
			environment           = textures.environment,
			openness              = textures.openness,
			eye_position          = cam.position,
		},
		true
}
