package render

import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"

// Renders `mesh` textured with `tex` in diffuse shading, serially. `shadow` and
// `prepared` are caller-owned scratch (allocated once). Returns false on a clip
// error.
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
) -> bool {
	textures := tiled.Pbr_Scene_Textures {
		base = tex,
	}
	return scene_pbr(
		fb,
		mesh,
		&textures,
		pbr.material_default(),
		cam,
		shadow,
		prepared,
		shadows_enabled,
		.Diffuse,
		diagnostics,
		chunks,
	)
}
