package render

import "src:camera"
import "src:gltf"
import meshes "src:mesh"

frame_mesh :: proc(mesh: ^meshes.Mesh, aspect: f32) -> camera.Camera {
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
	return camera.framed(mins, maxs, aspect)
}

frame_gltf :: proc(
	submeshes: ^[dynamic]gltf.Submesh,
	aspect: f32,
) -> camera.Camera {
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
	return camera.framed(mins, maxs, aspect)
}
