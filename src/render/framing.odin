package render

import "core:math"
import "src:assets"
import "src:assets/gltf"
import "src:render/camera"
import "src:render/tiled"
import "src:vmath"

// Head-on camera that fits the bounds, with margin, at the given aspect.
framed_camera_from_bounds :: proc(
	mins, maxs: vmath.Vec3,
	aspect: f32,
) -> camera.FREE_LOOK_CAMERA {
	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(tiled.SCENE_FOV_Y / 2))
	tan_half_x := tan_half_y * aspect
	xs := [2]f32{mins.x, maxs.x}
	ys := [2]f32{mins.y, maxs.y}
	zs := [2]f32{mins.z, maxs.z}
	dist: f32 = 0.01
	for corner_x in xs {
		for corner_y in ys {
			for corner_z in zs {
				dx := abs(corner_x - center.x)
				dy := abs(corner_y - center.y)
				dz := corner_z - center.z
				need := max(dz + dx / (0.85 * tan_half_x), dz + dy / (0.85 * tan_half_y))
				dist = max(dist, need)
			}
		}
	}
	return {position = {center.x, center.y, center.z + dist}, focus = center, has_focus = true}
}

mesh_framed_camera :: proc(mesh: ^assets.Mesh, aspect: f32) -> camera.FREE_LOOK_CAMERA {
	mins := mesh.positions[0]
	maxs := mins
	for position in mesh.positions {
		mins.x = min(mins.x, position.x)
		mins.y = min(mins.y, position.y)
		mins.z = min(mins.z, position.z)
		maxs.x = max(maxs.x, position.x)
		maxs.y = max(maxs.y, position.y)
		maxs.z = max(maxs.z, position.z)
	}
	return framed_camera_from_bounds(mins, maxs, aspect)
}

gltf_scene_framed_camera :: proc(
	submeshes: ^[dynamic]gltf.Submesh,
	aspect: f32,
) -> camera.FREE_LOOK_CAMERA {
	mins := submeshes[0].mesh.positions[0]
	maxs := mins
	for i in 0 ..< len(submeshes^) {
		for position in submeshes^[i].mesh.positions {
			mins.x = min(mins.x, position.x)
			mins.y = min(mins.y, position.y)
			mins.z = min(mins.z, position.z)
			maxs.x = max(maxs.x, position.x)
			maxs.y = max(maxs.y, position.y)
			maxs.z = max(maxs.z, position.z)
		}
	}
	return framed_camera_from_bounds(mins, maxs, aspect)
}
