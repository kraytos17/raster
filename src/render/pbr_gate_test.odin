package render

import "core:testing"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:render/floor"

// M5 gate: the 8 `pbr-profile` framebuffer checksums from docs/perf-history.md
// (legacy-impl), reproduced through the serial Odin PBR path at 640x480.
// Setup (mesh, material, camera) matches bench/texture_layout_benchmark.cpp.
PBR_GATE_CAMERA :: FREE_LOOK_CAMERA {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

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

// Shared gate scene: bundled sphere mesh, demo PBR material, and the
// re-encoded base texture for the diffuse controls. Used by the serial and
// tiled gates.
load_pbr_gate_scene :: proc(
	t: ^testing.T,
) -> (
	assets.Mesh,
	assets.Loaded_Pbr_Material,
	memory.Texture2D,
) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)

	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, assets.Asset_Error.None)

	// Encoded base: mip-0 texels of the sRGB base rearranged to row-major,
	// re-encoded as byte-domain (mirrors the bench's encoded_base image).
	base_level := loaded.base_color_texture.levels[0]
	pixels := make([]u32, base_level.width * base_level.height, context.temp_allocator)
	for row in 0 ..< base_level.height {
		for col in 0 ..< base_level.width {
			pixels[row * base_level.width + col] =
				base_level.texels[memory.layout_index(.Tiled_4x4, base_level.width, base_level.height, row, col)]
		}
	}
	encoded_base, encoded_err := memory.texture_init(
		base_level.width,
		base_level.height,
		pixels,
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, encoded_err, memory.Texture_Error.None)
	return mesh, loaded, encoded_base
}

pbr_gate_variant_setup :: proc(
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^memory.Texture2D,
	variant: Pbr_Gate_Variant,
) -> (
	textures: Pbr_Scene_Textures,
	material: pbr.Material,
) {
	base := &loaded.base_color_texture
	if variant.base_encoded {
		base = encoded_base
	}
	textures = Pbr_Scene_Textures {
		base = base,
	}
	if variant.use_mr {
		textures.metallic_roughness = &loaded.metallic_roughness_texture
	}
	if variant.use_normal {
		textures.normal_map = &loaded.normal_map_texture
	}
	if variant.use_env {
		textures.environment = &loaded.environment
	}
	material = loaded.factors
	material.env_specular_scale = variant.env_specular_scale
	return textures, material
}

render_pbr_gate_variant :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^memory.Texture2D,
	variant: Pbr_Gate_Variant,
) -> u64 {
	textures, material := pbr_gate_variant_setup(loaded, encoded_base, variant)
	fb, fb_err := memory.framebuffer_init(640, 480)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	ok := render_scene_pbr(
		&fb,
		mesh,
		&textures,
		material,
		PBR_GATE_CAMERA,
		&shadow,
		&prepared,
		true,
		variant.shading,
	)
	testing.expect(t, ok, "render ok")

	return gate_checksum(fb.color)
}

@(test)
test_m5_gate_pbr_profile_checksums :: proc(t: ^testing.T) {
	mesh, loaded, encoded_base := load_pbr_gate_scene(t)
	defer assets.mesh_destroy(&mesh)
	defer assets.loaded_pbr_material_destroy(&loaded)
	defer memory.texture_destroy(&encoded_base)

	for variant in PBR_GATE_VARIANTS {
		testing.expect_value(
			t,
			render_pbr_gate_variant(t, &mesh, &loaded, &encoded_base, variant),
			variant.checksum,
		)
	}
}
