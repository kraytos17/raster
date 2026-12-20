package render

import "core:math"
import "core:slice"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:vmath"

// Bound PBR textures for one draw. Nil pointers leave that input unbound:
// no MR map uses factors directly, no normal map skips perturbation, no
// environment keeps the legacy ambient fill.
Punctual_Kind :: enum u8 {
	Directional,
	Point,
	Spot,
}

Punctual_Light :: struct {
	radiance:     vmath.Vec3f,
	position:     vmath.Vec3f,
	direction:    vmath.Vec3f,
	range:        f32,
	inner_cosine: f32,
	outer_cosine: f32,
	kind:         Punctual_Kind,
}

MAX_PUNCTUAL_LIGHTS :: 8

authored_sun :: proc(
	lights: []assets.Gltf_Light,
) -> (
	toward: vmath.Vec3f,
	radiance: vmath.Vec3f,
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
	base:                  ^memory.Texture2D,
	metallic_roughness:    ^memory.Texture2D,
	normal_map:            ^memory.Texture2D,
	emissive:              ^memory.Texture2D,
	occlusion:             ^memory.Texture2D,
	clearcoat:             ^memory.Texture2D,
	clearcoat_roughness:   ^memory.Texture2D,
	specular:              ^memory.Texture2D,
	specular_color:        ^memory.Texture2D,
	sheen_color:           ^memory.Texture2D,
	sheen_roughness:       ^memory.Texture2D,
	anisotropy:            ^memory.Texture2D,
	iridescence:           ^memory.Texture2D,
	iridescence_thickness: ^memory.Texture2D,
	transmission:          ^memory.Texture2D,
	transmission_factor:   ^memory.Texture2D,
	lights:                []assets.Gltf_Light,
	environment:           ^assets.Ibl_Environment,
}

// Validated draw state shared by the serial and tiled scene entries:
// framebuffer cleared, camera and light rig built, shader uniforms filled
// (no shadow map bound yet).
Pbr_Draw_State :: struct {
	shader:                Floor_Shader,
	light_view_projection: vmath.Mat4f,
}

// Fixed sun light rig (camera-independent): light view-projection matrix
// shared by serial and tiled shadow rendering.
scene_light_view_projection :: proc(sun_toward: vmath.Vec3f = {}) -> vmath.Mat4f {
	sun :=
		vmath.length_squared(sun_toward) > 0 ? vmath.normalize(sun_toward) : vmath.normalize(vmath.Vec3f{0, 3, 4})
	light_eye := vmath.Vec3f {
		sun.x * SHADOW_EYE_DISTANCE,
		sun.y * SHADOW_EYE_DISTANCE,
		sun.z * SHADOW_EYE_DISTANCE,
	}

	light_view := vmath.look_at4f(light_eye, {0, 0, 0}, {0, 1, 0})
	light_projection := vmath.ortho_reverse_z4f(
		-SHADOW_HALF_EXTENT,
		SHADOW_HALF_EXTENT,
		-SHADOW_HALF_EXTENT,
		SHADOW_HALF_EXTENT,
		SHADOW_NEAR,
		SHADOW_FAR,
	)
	return vmath.mul(light_projection, light_view)
}

// Builds a mipmapped texture from the framebuffer's current contents for
// screen-space transmission sampling. HDR values are clamped to [0, 1].
// The caller owns the result and must texture_destroy it.
make_transmission_texture :: proc(
	fb: ^memory.Framebuffer,
	allocator := context.allocator,
) -> (
	memory.Texture2D,
	bool,
) {
	pixels := make([]u32, fb.width * fb.height, allocator)
	if fb.hdr != nil {
		for i in 0 ..< fb.width * fb.height {
			r := u32(clamp(fb.hdr[i * 3], 0, 1) * 255 + 0.5)
			g := u32(clamp(fb.hdr[i * 3 + 1], 0, 1) * 255 + 0.5)
			b := u32(clamp(fb.hdr[i * 3 + 2], 0, 1) * 255 + 0.5)
			pixels[i] = 0xFF000000 | r << 16 | g << 8 | b
		}
	} else {
		copy(pixels, fb.color)
	}

	tex, tex_err := memory.texture_init(fb.width, fb.height, pixels, allocator = allocator)
	delete(pixels, allocator)
	if tex_err != .None {
		return {}, false
	}
	return tex, true
}

pbr_draw_state :: proc(
	fb: ^memory.Framebuffer,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	camera: FREE_LOOK_CAMERA,
	shading: Floor_Shading,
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
	cosine_pitch := math.cos(camera.pitch)
	direction := vmath.Vec3f {
		math.sin(camera.yaw) * cosine_pitch,
		math.sin(camera.pitch),
		-math.cos(camera.yaw) * cosine_pitch,
	}

	camera_up: vmath.Vec3f = abs(direction.y) > 0.99 ? {0, 0, 1} : {0, 1, 0}
	view := vmath.look_at4f(camera.position, camera.position + direction, camera_up)
	aspect := f32(fb.width) / f32(fb.height)
	fov_y := camera.fov_y if camera.fov_y > 0 else SCENE_FOV_Y
	near_plane := camera.near_plane if camera.near_plane > 0 else SCENE_NEAR
	far_plane := camera.far_plane if camera.far_plane > 0 else SCENE_FAR
	projection := vmath.perspective_reverse_z4f(fov_y, aspect, near_plane, far_plane)
	sun_toward := vmath.normalize(vmath.Vec3f{0, 3, 4})
	sun_radiance := vmath.Vec3f{SCENE_SUN_SCALE, SCENE_SUN_SCALE, SCENE_SUN_SCALE}
	sun_scale: f32 = SCENE_SUN_SCALE
	punctual: [MAX_PUNCTUAL_LIGHTS]Punctual_Light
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
			if punctual_count >= MAX_PUNCTUAL_LIGHTS {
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
				kind         = Punctual_Kind(light.kind),
			}
			punctual_count += 1
		}
	}

	sun := sun_toward
	state.light_view_projection = scene_light_view_projection(sun_toward)
	state.shader = Floor_Shader {
		model_view_projection         = vmath.mul(projection, view),
		light_view_projection         = state.light_view_projection,
		texture                       = textures.base,
		sun_direction                 = sun,
		ambient                       = SCENE_AMBIENT,
		sun_scale                     = sun_scale,
		sun_radiance                  = sun_radiance,
		punctual                      = punctual,
		punctual_count                = punctual_count,
		shadow_bias                   = SHADOW_BIAS,
		shadow_slope                  = SHADOW_SLOPE,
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
		eye_position                  = camera.position,
	}
	return state, true
}

// Renders `mesh` from `camera` with the floor shader in either shading mode.
// Setup (clear values, free-look view, reverse-Z projection, sun, light
// rig, shadow pass) matches render_scene_diffuse exactly; only the shader
// uniforms and the mesh draw differ. Returns false on a clip error or when
// a bound PBR texture has the wrong shape or color space.
render_scene_pbr :: proc(
	fb: ^memory.Framebuffer,
	mesh: ^assets.Mesh,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	camera: FREE_LOOK_CAMERA,
	shadow: ^Shadow_Map,
	prepared: ^[dynamic]Prepared_Triangle,
	shadows_enabled: bool,
	shading: Floor_Shading,
	diagnostics: ^SceneRenderDiagnostics = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3f = {},
	clear_framebuffer := true,
) -> bool {
	if diagnostics != nil {
		diagnostics_reset(diagnostics)
	}
	if !assets.valid_scene_chunks(chunks, len(mesh.indices) / 3) {
		return false
	}

	lod_point := lod
	if lod_point == (vmath.Vec3f{}) {
		lod_point = camera.position
	}

	draw_state, ok := pbr_draw_state(fb, textures, material, camera, shading, clear_framebuffer)
	if !ok {
		return false
	}
	if shadows_enabled {
		if !render_shadow_map(
			shadow,
			draw_state.light_view_projection,
			mesh,
			prepared,
			chunks,
			lod_point,
			draw_state.shader.material.double_sided,
		) {
			return false
		}
		draw_state.shader.shadow_map = shadow
	}
	if shading == .Pbr {
		return draw_pbr_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks, lod_point)
	}
	return draw_floor_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks, lod_point)
}
