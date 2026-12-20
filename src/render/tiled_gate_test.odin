package render

import "core:mem"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import tex "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"

Pbr_Gate_Variant :: struct {
	name:               string,
	base_encoded:       bool, // use the re-encoded base (diffuse controls)
	use_mr:             bool,
	use_normal:         bool,
	use_env:            bool,
	env_specular_scale: f32,
	shading:            floor.Shading,
	checksum:           u64,
}

PBR_GATE_VARIANTS := [8]Pbr_Gate_Variant {
	{name = "direct only", shading = .Pbr, checksum = 0xfe23087f57cbf7ea},
	{
		name = "metallic-roughness only",
		use_mr = true,
		shading = .Pbr,
		checksum = 0xedc7cc941a2b1a3a,
	},
	{name = "normal map only", use_normal = true, shading = .Pbr, checksum = 0xe236de371151c24c},
	{name = "diffuse IBL only", use_env = true, shading = .Pbr, checksum = 0x06d88ad8d4a9f40a},
	{
		name = "specular IBL only",
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		checksum = 0x94a34111999c22ce,
	},
	{
		name = "full material",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		checksum = 0x9beff7c1d4f42477,
	},
	{
		name = "diffuse baseline",
		base_encoded = true,
		shading = .Diffuse,
		checksum = 0xa67d2cd1c07d52a4,
	},
	{name = "diffuse with sRGB base", shading = .Diffuse, checksum = 0x7cd70c3b974807f5},
}

render_tiled_gate_variant :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^tex.Texture2D,
	variant: Pbr_Gate_Variant,
	renderer: ^tiled.Tile_Renderer,
) -> u64 {
	textures, material := pbr_gate_variant_setup(loaded, encoded_base, variant)
	fb, fb_err := memory.framebuffer_init(640, 480)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	ok := tiled.scene_tiled(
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
	defer tex.destroy(&encoded_base)

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 4))
	defer tiled.tile_renderer_destroy(&renderer)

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

	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}
	textures := tiled.Pbr_Scene_Textures {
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
		scene_pbr(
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

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 3))
	defer tiled.tile_renderer_destroy(&renderer)
	tiled_frame, tiled_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_frame)
	testing.expect(
		t,
		tiled.scene_tiled(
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
		if pixel != tiled.SCENE_CLEAR_COLOR {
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
	texture, tex_err := tex.init(8, 8, pixels, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, tex_err, tex.Error.None)
	defer tex.destroy(&texture)

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	camera := camera.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	textures := tiled.Pbr_Scene_Textures {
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
		scene_pbr(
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

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 4))
	defer tiled.tile_renderer_destroy(&renderer)
	tiled_frame, tiled_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_frame)
	testing.expect(
		t,
		tiled.scene_tiled(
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
	base, base_err := tex.init(1, 1, []u32{0xFF336699}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, base_err, tex.Error.None)
	defer tex.destroy(&base)

	mesh := assets.Mesh{}
	append(&mesh.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&mesh.normals, {0, 0, 1}, {0, 0, 1}, {0, 0, 1})
	append(&mesh.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&mesh.indices, 0, 1, 2, 0, 2, 1)
	defer assets.mesh_destroy(&mesh)

	textures := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 4, backing))
	defer tiled.tile_renderer_destroy(&renderer)

	fb, fb_err := memory.framebuffer_init(64, 64, backing)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	testing.expect(
		t,
		tiled.scene_tiled(&fb, &mesh, &textures, material, camera, &renderer.state, true, .Pbr),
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
		tiled.scene_tiled(&fb, &mesh, &textures, material, camera, &renderer.state, true, .Pbr),
		"repeat render ok",
	)
	testing.expect_value(t, tracker.total_allocation_count, allocations_before)
	testing.expect_value(t, tracker.total_memory_allocated, bytes_before)
	context.allocator = backing
}
