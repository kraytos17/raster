package render

import "core:math"
import "core:slice"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"
import "src:vmath"

// Renders `mesh` textured with `texture` from `camera` into `fb`. `shadow`
// and `prepared` are caller-owned scratch (allocated once). Returns false on
// a clip error.
scene_diffuse :: proc(
	fb: ^framebuffer.Framebuffer,
	mesh: ^meshes.Mesh,
	tex: ^texture.Texture,
	cam: camera.Camera,
	shadow: ^shadows.Map,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	shadows_enabled: bool,
	diagnostics: ^shade.Stats = nil,
	chunks: []meshes.Chunk = nil,
	lod: vmath.Vec3 = {},
) -> bool {
	if diagnostics != nil {
		shade.diagnostics_reset(diagnostics)
	}
	if !meshes.valid_chunks(chunks, len(mesh.indices) / 3) {
		return false
	}

	lod_point := lod
	if lod_point == (vmath.Vec3{}) {
		lod_point = cam.position
	}

	slice.fill(fb.color, tiled.SCENE_CLEAR_COLOR)
	framebuffer.clear_hdr(fb, tiled.SCENE_CLEAR_COLOR)
	slice.fill(fb.depth, 0)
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
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	near_plane := cam.near_plane if cam.near_plane > 0 else camera.DEFAULT_NEAR
	far_plane := cam.far_plane if cam.far_plane > 0 else camera.DEFAULT_FAR
	projection := vmath.perspective_reverse_z(fov_y, aspect, near_plane, far_plane)
	sun := vmath.normalize(vmath.Vec3{0, 3, 4})
	light_eye := vmath.Vec3 {
		sun.x * shadows.EYE_DISTANCE,
		sun.y * shadows.EYE_DISTANCE,
		sun.z * shadows.EYE_DISTANCE,
	}

	light_view := vmath.look_at(light_eye, {0, 0, 0}, {0, 1, 0})
	light_projection := vmath.ortho_reverse_z(
		-shadows.HALF_EXTENT,
		shadows.HALF_EXTENT,
		-shadows.HALF_EXTENT,
		shadows.HALF_EXTENT,
		shadows.NEAR,
		shadows.FAR,
	)

	light_view_projection := vmath.mul(light_projection, light_view)
	shader := shade.Shader {
		model_view_projection = vmath.mul(projection, view),
		light_view_projection = light_view_projection,
		texture               = tex,
		sun_direction         = sun,
		ambient               = shade.SCENE_AMBIENT,
		sun_scale             = shade.SCENE_SUN_SCALE,
		shadow_bias           = shadows.BIAS,
		shadow_slope          = shadows.SLOPE,
	}
	if shadows_enabled {
		if !tiled.render_shadow_map(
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
	return shade.draw_floor_mesh(fb, &shader, mesh, diagnostics, chunks, lod_point)
}
