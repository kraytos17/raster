package render

import "core:mem"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:render/floor"

render_tiled_gate_variant :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^memory.Texture2D,
	variant: Pbr_Gate_Variant,
	renderer: ^Tile_Renderer,
) -> u64 {
	textures, material := pbr_gate_variant_setup(loaded, encoded_base, variant)
	fb, fb_err := memory.framebuffer_init(640, 480)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	ok := render_scene_tiled(
		&fb,
		mesh,
		&textures,
		material,
		PBR_GATE_CAMERA,
		&renderer.state,
		true,
		variant.shading,
	)
	testing.expect(t, ok, "tiled render ok")
	return gate_checksum(fb.color)
}

// M6 gate: every pbr-profile variant renders bit-identical through the
// tiled path, matching both the serial renders and the anchored checksums.
@(test)
test_m6_gate_tiled_matches_serial :: proc(t: ^testing.T) {
	mesh, loaded, encoded_base := load_pbr_gate_scene(t)
	defer assets.mesh_destroy(&mesh)
	defer assets.loaded_pbr_material_destroy(&loaded)
	defer memory.texture_destroy(&encoded_base)

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 4))
	defer tile_renderer_destroy(&renderer)

	for variant in PBR_GATE_VARIANTS {
		serial := render_pbr_gate_variant(t, &mesh, &loaded, &encoded_base, variant)
		tiled := render_tiled_gate_variant(t, &mesh, &loaded, &encoded_base, variant, &renderer)
		testing.expect_value(t, tiled, serial)
		testing.expect_value(t, tiled, variant.checksum)
	}
}

// Loaded sidecar textures and factors produce the same serial and tiled
// PBR frame (mirrors the material-loader parity case; it must live in
// render to avoid an assets<->render import cycle).
@(test)
test_tiled_loaded_material_matches_serial :: proc(t: ^testing.T) {
	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, assets.Asset_Error.None)
	defer assets.loaded_pbr_material_destroy(&loaded)
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}
	textures := Pbr_Scene_Textures {
		base = &loaded.base_color_texture,
	}
	if loaded.has_metallic_roughness_texture {
		textures.metallic_roughness = &loaded.metallic_roughness_texture
	}

	serial_frame, serial_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, serial_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&serial_frame)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		render_scene_pbr(
			&serial_frame,
			&mesh,
			&textures,
			loaded.factors,
			camera,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"serial render ok",
	)

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 3))
	defer tile_renderer_destroy(&renderer)
	tiled_frame, tiled_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_frame)
	testing.expect(
		t,
		render_scene_tiled(
			&tiled_frame,
			&mesh,
			&textures,
			loaded.factors,
			camera,
			&renderer.state,
			true,
			.Pbr,
		),
		"tiled render ok",
	)

	testing.expect(t, slice.equal(tiled_frame.color, serial_frame.color), "color parity")
	testing.expect(t, slice.equal(tiled_frame.depth, serial_frame.depth), "depth parity")
	covered := 0
	for pixel in serial_frame.color {
		if pixel != SCENE_CLEAR_COLOR {
			covered += 1
		}
	}
	testing.expect(t, covered > 100, "scene must cover pixels")
}

// Diffuse tiled rendering matches serial color and depth.
@(test)
test_tiled_diffuse_matches_serial :: proc(t: ^testing.T) {
	pixels := make([]u32, 64, context.temp_allocator)
	for y in 0 ..< 8 {
		for x in 0 ..< 8 {
			pixels[y * 8 + x] = 0xFFFFAA33 if (x + y) % 2 == 0 else 0xFF3377DD
		}
	}
	texture, tex_err := memory.texture_init(8, 8, pixels, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, tex_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	camera := FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	material := pbr.Material{}

	serial_frame, serial_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, serial_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&serial_frame)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		render_scene_pbr(
			&serial_frame,
			&mesh,
			&textures,
			material,
			camera,
			&shadow,
			&prepared,
			true,
			.Diffuse,
		),
		"serial render ok",
	)

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 4))
	defer tile_renderer_destroy(&renderer)
	tiled_frame, tiled_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_frame)
	testing.expect(
		t,
		render_scene_tiled(
			&tiled_frame,
			&mesh,
			&textures,
			material,
			camera,
			&renderer.state,
			true,
			.Diffuse,
		),
		"tiled render ok",
	)

	testing.expect(t, slice.equal(tiled_frame.color, serial_frame.color), "color parity")
	testing.expect(t, slice.equal(tiled_frame.depth, serial_frame.depth), "depth parity")
}

// A warmed tiled renderer repeats a full frame (shadow + draw) without
// allocating: bins and per-worker scratch keep their capacity.
@(test)
test_tiled_repeat_render_allocates_nothing :: proc(t: ^testing.T) {
	backing := context.allocator
	base, base_err := memory.texture_init(1, 1, []u32{0xFF336699}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, base_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&base)

	mesh := assets.Mesh{}
	append(&mesh.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&mesh.normals, {0, 0, 1}, {0, 0, 1}, {0, 0, 1})
	append(&mesh.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&mesh.indices, 0, 1, 2, 0, 2, 1)
	defer assets.mesh_destroy(&mesh)

	textures := Pbr_Scene_Textures {
		base = &base,
	}
	material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 4, backing))
	defer tile_renderer_destroy(&renderer)

	fb, fb_err := memory.framebuffer_init(64, 64, backing)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	testing.expect(
		t,
		render_scene_tiled(&fb, &mesh, &textures, material, camera, &renderer.state, true, .Pbr),
		"warm render ok",
	)

	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, backing)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	allocations_before := tracker.total_allocation_count
	bytes_before := tracker.total_memory_allocated
	testing.expect(
		t,
		render_scene_tiled(&fb, &mesh, &textures, material, camera, &renderer.state, true, .Pbr),
		"repeat render ok",
	)
	testing.expect_value(t, tracker.total_allocation_count, allocations_before)
	testing.expect_value(t, tracker.total_memory_allocated, bytes_before)
	context.allocator = backing
}
