package render

import "core:slice"
import "core:testing"
import "src:asset"
import "src:framebuffer"
import materials "src:material"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"

@(private = "file")
Pbr_Gate_Variant :: struct {
	name:               string,
	base_encoded:       bool, // use the re-encoded base (diffuse control)
	use_mr:             bool,
	use_normal:         bool,
	use_env:            bool,
	env_specular_scale: f32,
	shading:            shade.Shading,
	checksum:           u64,
}

// The pinned `pbr-profile` framebuffer checksums of docs/perf-history.md.
@(private = "file")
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
		checksum = 0xd13085f3304027ae,
	},
	{
		name = "full material",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		checksum = 0x33d387c69a034404,
	},
	{
		name = "diffuse baseline",
		base_encoded = true,
		shading = .Diffuse,
		checksum = 0xa67d2cd1c07d52a4,
	},
	{name = "diffuse with sRGB base", shading = .Diffuse, checksum = 0x7cd70c3b974807f5},
}

@(private = "file")
gate_checksum :: proc(pixels: []u32) -> (hash: u64) {
	for texel in pixels {
		hash = hash * 0x100000001B3 + u64(texel)
	}
	return
}

// The benchmark's scene renders to the pinned pixels through both the serial and
// the tiled path, with identical depth.
@(test)
test_pbr_profile_checksums_hold_serial_and_tiled :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	loaded, load_err := materials.load("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, asset.Error.None)
	defer materials.destroy(&loaded)

	// The sRGB base's mip 0, row-major again and read as plain bytes.
	level := loaded.base_color_texture.levels[0]
	pixels := make([]u32, level.width * level.height, context.temp_allocator)
	for row in 0 ..< level.height {
		for col in 0 ..< level.width {
			index := texture.layout_index(.Tiled_4x4, level.width, level.height, row, col)
			pixels[row * level.width + col] = level.texels[index]
		}
	}
	encoded_base, encoded_err := texture.init(
		level.width,
		level.height,
		pixels,
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, encoded_err, texture.Error.None)
	defer texture.destroy(&encoded_base)

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 4))
	defer tiled.renderer_destroy(&renderer)

	for variant in PBR_GATE_VARIANTS {
		textures := tiled.Pbr_Scene_Textures {
			base = variant.base_encoded ? &encoded_base : &loaded.base_color_texture,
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
		material: pbr.Material = loaded.factors
		material.env_specular_scale = variant.env_specular_scale

		serial, serial_err := framebuffer.init(640, 480)
		testing.expect_value(t, serial_err, framebuffer.Error.None)
		defer framebuffer.destroy(&serial)
		tiled_fb, tiled_err := framebuffer.init(640, 480)
		testing.expect_value(t, tiled_err, framebuffer.Error.None)
		defer framebuffer.destroy(&tiled_fb)
		shadow := shadows.init()
		defer shadows.destroy(&shadow)
		prepared: [dynamic]shade.Prepared_Triangle
		defer delete(prepared)

		testing.expectf(
			t,
			scene_pbr(
				&serial,
				&mesh,
				&textures,
				material,
				PBR_ANCHOR_CAMERA,
				&shadow,
				&prepared,
				true,
				variant.shading,
			),
			"%s: serial render",
			variant.name,
		)
		testing.expectf(
			t,
			tiled.draw_mesh(
				&tiled_fb,
				&mesh,
				&textures,
				material,
				PBR_ANCHOR_CAMERA,
				&renderer.state,
				true,
				variant.shading,
			),
			"%s: tiled render",
			variant.name,
		)
		testing.expectf(
			t,
			gate_checksum(serial.color) == variant.checksum,
			"%s: serial checksum %x",
			variant.name,
			gate_checksum(serial.color),
		)
		testing.expectf(
			t,
			gate_checksum(tiled_fb.color) == variant.checksum,
			"%s: tiled checksum %x",
			variant.name,
			gate_checksum(tiled_fb.color),
		)
		testing.expectf(t, slice.equal(serial.depth, tiled_fb.depth), "%s: depth", variant.name)
	}
}
