package render

import "src:camera"
import "src:gltf"
import meshes "src:mesh"

frame_mesh :: proc(mesh: ^meshes.Mesh, aspect: f32) -> camera.Camera {
	box := meshes.EMPTY_BOUNDS
	meshes.grow(&box, mesh.positions[:])
	return camera.framed(box.min, box.max, aspect)
}

frame_gltf :: proc(submeshes: ^[dynamic]gltf.Submesh, aspect: f32) -> camera.Camera {
	box := meshes.EMPTY_BOUNDS
	for i in 0 ..< len(submeshes^) {
		meshes.grow(&box, submeshes^[i].mesh.positions[:])
	}
	return camera.framed(box.min, box.max, aspect)
}
