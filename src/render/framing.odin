package render

import "src:camera"
import "src:gltf"
import meshes "src:mesh"
import "src:vmath"

// What an empty scene frames: a unit box, rather than nothing.
@(private = "file")
EMPTY_FRAME :: camera.Camera{position = {0, 0, 3}, focus = vmath.Vec3{}}

frame_mesh :: proc(mesh: ^meshes.Mesh, aspect: f32) -> camera.Camera {
	if len(mesh.positions) == 0 {
		return EMPTY_FRAME
	}
	box := meshes.EMPTY_BOUNDS
	meshes.grow(&box, mesh.positions[:])
	return camera.framed(box.min, box.max, aspect)
}

// The starting camera: the authored one when the file has one, else the
// whole model framed.
authored_camera :: proc(authored: gltf.Authored_Camera) -> camera.Camera {
	return camera.from_forward(authored.position, authored.forward, authored.fov_y, authored.near, authored.far)
}

initial_camera :: proc(
	submeshes: ^[dynamic]gltf.Submesh,
	authored: gltf.Authored_Camera,
	aspect: f32,
) -> camera.Camera {
	if authored.fov_y > 0 {
		return authored_camera(authored)
	}
	return frame_gltf(submeshes, aspect)
}

frame_gltf :: proc(submeshes: ^[dynamic]gltf.Submesh, aspect: f32) -> camera.Camera {
	box := meshes.EMPTY_BOUNDS
	for i in 0 ..< len(submeshes^) {
		meshes.grow(&box, submeshes^[i].mesh.positions[:])
	}
	if box.min.x > box.max.x {
		return EMPTY_FRAME
	}
	return camera.framed(box.min, box.max, aspect)
}
