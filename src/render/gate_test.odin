package render

import "core:slice"
import "core:testing"
import "src:asset"
import "src:framebuffer"
import materials "src:material"
import meshes "src:mesh"
import "src:render/anchor"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"

// The pinned `pbr-profile` framebuffer checksums of docs/perf-history.md.
@(private = "file")
GATE := #partial [anchor.Variant_Id]u64 {
	.Direct = 0xfe23087f57cbf7ea,
	.Metallic_Roughness = 0xedc7cc941a2b1a3a,
	.Normal_Map = 0xe236de371151c24c,
	.Diffuse_Ibl = 0x06d88ad8d4a9f40a,
	.Specular_Ibl = 0xd13085f3304027ae,
	.Full = 0x33d387c69a034404,
	.Diffuse = 0xa67d2cd1c07d52a4,
	.Diffuse_Srgb = 0x7cd70c3b974807f5,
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

	encoded_base, encoded_err := anchor.encoded_base(&loaded)
	testing.expect_value(t, encoded_err, texture.Error.None)
	defer texture.destroy(&encoded_base)

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 4))
	defer tiled.renderer_destroy(&renderer)

	for id in anchor.Variant_Id {
		want := GATE[id]
		if want == 0 {
			continue
		}
		variant := anchor.VARIANTS[id]
		textures, material := anchor.variant_scene(&loaded, &encoded_base, id)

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
				anchor.CAMERA,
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
				{&mesh, textures, material, nil},
				anchor.CAMERA,
				&renderer.state,
				{variant.shading, true, true, 0, 0, nil},
			),
			"%s: tiled render",
			variant.name,
		)
		testing.expectf(
			t,
			framebuffer.checksum(serial.color) == want,
			"%s: serial checksum %x",
			variant.name,
			framebuffer.checksum(serial.color),
		)
		testing.expectf(
			t,
			framebuffer.checksum(tiled_fb.color) == want,
			"%s: tiled checksum %x",
			variant.name,
			framebuffer.checksum(tiled_fb.color),
		)
		testing.expectf(t, slice.equal(serial.depth, tiled_fb.depth), "%s: depth", variant.name)
	}
}
