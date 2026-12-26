package render

import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import shadows "src:shadow"
import "src:tiled"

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

	draw_state, ok := tiled.pbr_draw_state(fb, textures, material, cam, shading, clear_framebuffer)
	if !ok {
		return false
	}
	if shadows_enabled {
		if !tiled.render_shadow_map(
			shadow,
			draw_state.light_view_projection,
			mesh,
			prepared,
			chunks,
			draw_state.shader.material.double_sided,
		) {
			return false
		}
		draw_state.shader.shadow_map = shadow
	}
	if shading == .Pbr {
		return shade.draw_pbr_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks)
	}
	return shade.draw_floor_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks)
}
