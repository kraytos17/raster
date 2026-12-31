package render

import "core:slice"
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
		slots = #partial{.Base_Color = tex},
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

// Bound PBR textures for one draw. Nil pointers leave that input unbound:
// no MR map uses factors directly, no normal map skips perturbation, no
// environment keeps the flat ambient fill.
// Renders `mesh` from `camera` in either shading mode, serially: the reference
// the tiled renderer is tested against. Returns false on a clip error or when a
// bound PBR texture has the wrong shape or color space.
scene_pbr :: proc(
	fb: ^framebuffer.Framebuffer,
	mesh: ^meshes.Mesh,
	textures: ^tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.Camera,
	shadow: ^shadows.Map,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	shadows_enabled: bool,
	shading: shade.Shading,
	diagnostics: ^shade.Stats = nil,
	chunks: []meshes.Chunk = nil,
	clear_framebuffer := true,
) -> bool {
	if diagnostics != nil {
		shade.diagnostics_reset(diagnostics)
	}
	if !meshes.valid_chunks(chunks, len(mesh.indices) / 3) {
		return false
	}

	if !tiled.validate_textures(textures, shading) {
		return false
	}
	if clear_framebuffer {
		slice.fill(fb.color, tiled.SCENE_CLEAR_COLOR)
		framebuffer.clear_hdr(fb, tiled.SCENE_CLEAR_COLOR)
		slice.fill(fb.depth, 0)
	}
	shader, ok := tiled.pbr_shader(fb.width, fb.height, textures, material, cam, shading)
	if !ok {
		return false
	}
	if shadows_enabled {
		if !tiled.render_shadow_map(
			shadow,
			shader.light_view_projection,
			mesh,
			prepared,
			chunks,
			shader.material.double_sided,
		) {
			return false
		}
		shader.shadow = shadow
	}
	return shade.draw_mesh(fb, &shader, mesh, shading, diagnostics, chunks)
}

// Renders the OBJ scene's shadow map, which stays valid while the mesh and the
// fixed sun do not change.
obj_prepare :: proc(renderer: ^tiled.Renderer, mesh: ^meshes.Mesh, soft: bool) -> bool {
	if soft {
		casters := [1]tiled.Shadow_Caster{{mesh = mesh}}
		return tiled.soft_shadow_map(&renderer.state, {}, casters[:])
	}
	return tiled.shadow_map(
		&renderer.state.shadow_map,
		shadows.light_view_projection(),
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
