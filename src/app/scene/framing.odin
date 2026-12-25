package scene

import "src:camera"
import "src:render"

// Camera for the current render aspect: the whole model is framed and
// centered with margin for any mesh (including the OBJ "clipping sphere",
// whose curated SDL pose deliberately crosses the viewport edge).
camera_for_aspect :: proc(scene: ^Scene, aspect: f32) -> camera.Camera {
	if scene.use_gltf {
		return render.frame_gltf(scene.submeshes, aspect)
	}
	return render.frame_mesh(scene.mesh, aspect)
}
