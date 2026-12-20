package render

import "core:math"
import "core:slice"
import "src:assets"
import "src:memory"
import "src:vmath"

FREE_LOOK_CAMERA :: struct {
	position:   vmath.Vec3f,
	yaw, pitch: f32,
	focus:      vmath.Vec3f,
	has_focus:  bool,
}

SCENE_CLEAR_COLOR :: 0xFF101018
SCENE_FOV_Y :: 1.2566371
SCENE_NEAR :: 0.005
SCENE_FAR :: 100
SCENE_AMBIENT :: 0.4
SCENE_SUN_SCALE :: 0.6

// Renders `mesh` textured with `texture` from `camera` into `fb`. `shadow`
// and `prepared` are caller-owned scratch (allocated once). Returns false on
// a clip error.
render_scene_diffuse :: proc(
	fb: ^memory.Framebuffer,
	mesh: ^assets.Mesh,
	texture: ^memory.Texture2D,
	camera: FREE_LOOK_CAMERA,
	shadow: ^Shadow_Map,
	prepared: ^[dynamic]Prepared_Triangle,
	shadows_enabled: bool,
	diagnostics: ^SceneRenderDiagnostics = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3f = {},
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

	slice.fill(fb.color, SCENE_CLEAR_COLOR)
	memory.framebuffer_clear_hdr(fb, SCENE_CLEAR_COLOR)
	slice.fill(fb.depth, 0)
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
	projection := vmath.perspective_reverse_z4f(SCENE_FOV_Y, aspect, SCENE_NEAR, SCENE_FAR)
	sun := vmath.normalize(vmath.Vec3f{0, 3, 4})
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

	light_view_projection := vmath.mul(light_projection, light_view)
	shader := Floor_Shader {
		model_view_projection = vmath.mul(projection, view),
		light_view_projection = light_view_projection,
		texture               = texture,
		sun_direction         = sun,
		ambient               = SCENE_AMBIENT,
		sun_scale             = SCENE_SUN_SCALE,
		shadow_bias           = SHADOW_BIAS,
		shadow_slope          = SHADOW_SLOPE,
	}
	if shadows_enabled {
		if !render_shadow_map(
			shadow,
			light_view_projection,
			mesh,
			prepared,
			chunks,
			lod_point,
			shader.material.double_sided,
		) {
			return false
		}
		shader.shadow_map = shadow
	}
	return draw_floor_mesh(fb, &shader, mesh, diagnostics, chunks, lod_point)
}

// Movement speed. With a focus point (framed cameras), speed is proportional
// to the distance to the subject, so a frame's step is always a small
// fraction of the remaining distance at any model scale (sub-unit models
// cannot be tunneled through in a few frames). Without a focus, the legacy
// origin-based clamp applies (curated default pose, test cameras).
free_look_movement_speed :: proc(camera: FREE_LOOK_CAMERA) -> f32 {
	if camera.has_focus {
		return vmath.length(camera.position - camera.focus) * 0.8
	}
	return clamp(vmath.length(camera.position) * 0.8, 2.5, 20)
}
