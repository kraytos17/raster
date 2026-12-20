package render

import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"

// Bound PBR textures for one draw. Nil pointers leave that input unbound:
// no MR map uses factors directly, no normal map skips perturbation, no
// environment keeps the legacy ambient fill.
// Builds a mipmapped texture from the framebuffer's current contents for
// screen-space transmission sampling. HDR values are clamped to [0, 1].
// The caller owns the result and must texture_destroy it.
make_transmission_texture :: proc(
	fb: ^memory.Framebuffer,
	allocator := context.allocator,
) -> (
	texture.Texture2D,
	bool,
) {
	pixels := make([]u32, fb.width * fb.height, allocator)
	if fb.hdr != nil {
		for i in 0 ..< fb.width * fb.height {
			r := u32(clamp(fb.hdr[i * 3], 0, 1) * 255 + 0.5)
			g := u32(clamp(fb.hdr[i * 3 + 1], 0, 1) * 255 + 0.5)
			b := u32(clamp(fb.hdr[i * 3 + 2], 0, 1) * 255 + 0.5)
			pixels[i] = 0xFF000000 | r << 16 | g << 8 | b
		}
	} else {
		copy(pixels, fb.color)
	}

	tex, tex_err := texture.init(fb.width, fb.height, pixels, allocator = allocator)
	delete(pixels, allocator)
	if tex_err != .None {
		return {}, false
	}
	return tex, true
}

// Renders `mesh` from `camera` with the floor shader in either shading mode.
// Setup (clear values, free-look view, reverse-Z projection, sun, light
// rig, shadow pass) matches scene_diffuse exactly; only the shader
// uniforms and the mesh draw differ. Returns false on a clip error or when
// a bound PBR texture has the wrong shape or color space.
scene_pbr :: proc(
	fb: ^memory.Framebuffer,
	mesh: ^assets.Mesh,
	textures: ^tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	cam: camera.FREE_LOOK_CAMERA,
	shadow: ^floor.Shadow_Map,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	shadows_enabled: bool,
	shading: floor.Shading,
	diagnostics: ^floor.Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
	clear_framebuffer := true,
) -> bool {
	if diagnostics != nil {
		floor.diagnostics_reset(diagnostics)
	}
	if !assets.valid_scene_chunks(chunks, len(mesh.indices) / 3) {
		return false
	}

	lod_point := lod
	if lod_point == (vmath.Vec3{}) {
		lod_point = cam.position
	}

	draw_state, ok := tiled.pbr_draw_state(fb, textures, material, cam, shading, clear_framebuffer)
	if !ok {
		return false
	}
	if shadows_enabled {
		if !tiled.shadow_map(
			shadow,
			draw_state.light_view_projection,
			mesh,
			prepared,
			chunks,
			lod_point,
			draw_state.shader.material.double_sided,
		) {
			return false
		}
		draw_state.shader.shadow_map = shadow
	}
	if shading == .Pbr {
		return floor.draw_pbr_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks, lod_point)
	}
	return floor.draw_floor_mesh(fb, &draw_state.shader, mesh, diagnostics, chunks, lod_point)
}
