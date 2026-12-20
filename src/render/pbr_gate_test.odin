package render

import "core:testing"
import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"

// M5 gate: the 8 `pbr-profile` framebuffer checksums from docs/perf-history.md
// (legacy-impl), reproduced through the serial Odin PBR path at 640x480.
// Setup (mesh, material, camera) matches bench/texture_layout_benchmark.cpp.
PBR_GATE_CAMERA :: camera.FREE_LOOK_CAMERA {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

// Shared gate scene: bundled sphere mesh, demo PBR material, and the
// re-encoded base texture for the diffuse controls. Used by the serial and
// tiled gates.
load_pbr_gate_scene :: proc(
	t: ^testing.T,
) -> (
	assets.Mesh,
	assets.Loaded_Pbr_Material,
	texture.Texture2D,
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
				base_level.texels[texture.layout_index(.Tiled_4x4, base_level.width, base_level.height, row, col)]
		}
	}
	encoded_base, encoded_err := texture.init(
		base_level.width,
		base_level.height,
		pixels,
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, encoded_err, texture.Error.None)
	return mesh, loaded, encoded_base
}

pbr_gate_variant_setup :: proc(
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^texture.Texture2D,
	variant: Pbr_Gate_Variant,
) -> (
	textures: tiled.Pbr_Scene_Textures,
	material: pbr.Material,
) {
	base := &loaded.base_color_texture
	if variant.base_encoded {
		base = encoded_base
	}
	textures = tiled.Pbr_Scene_Textures {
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
	encoded_base: ^texture.Texture2D,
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

	ok := scene_pbr(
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
	defer texture.destroy(&encoded_base)

	for variant in PBR_GATE_VARIANTS {
		testing.expect_value(
			t,
			render_pbr_gate_variant(t, &mesh, &loaded, &encoded_base, variant),
			variant.checksum,
		)
	}
}
