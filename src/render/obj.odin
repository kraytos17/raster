package render

import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:texture"
import "src:shadow"
import "src:tiled"

// Renders the OBJ scene's shadow map, which stays valid while the mesh and the
// fixed sun do not change.
obj_prepare :: proc(renderer: ^tiled.Renderer, mesh: ^meshes.Mesh, soft: bool) -> bool {
	if soft {
		casters := [1]tiled.Shadow_Caster{{mesh = mesh}}
		return tiled.soft_shadow_map(&renderer.state, {}, casters[:])
	}
	return tiled.shadow_map(
		&renderer.state.shadow_map,
		shadow.light_view_projection(),
		mesh,
		&renderer.state,
	)
}

// Draws the OBJ scene with the shadow map from obj_prepare.
obj_frame :: proc(
	fb: ^framebuffer.Framebuffer,
	mesh: ^meshes.Mesh,
	tex: ^texture.Texture,
	renderer: ^tiled.Renderer,
	cam: camera.Camera,
) -> bool {
	textures := tiled.Pbr_Scene_Textures {
		slots = #partial{.Base_Color = tex},
	}
	return tiled.draw_mesh(
		fb,
		{mesh, textures, {}, nil},
		cam,
		&renderer.state,
		{.Diffuse, true, true, 0, 0, nil},
		shadows_pre_rendered = true,
	)
}
