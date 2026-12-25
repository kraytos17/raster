package render

import "core:testing"
import "src:asset"
import cameras "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:shade"
import shadows "src:shadow"
import "src:targa"
import "src:texture"

gate_checksum :: proc(pixels: []u32) -> u64 {
	hash: u64
	for texel in pixels {
		hash = hash * 0x100000001B3 + u64(texel)
	}
	return hash
}

@(private = "file")
render_diffuse_variant :: proc(t: ^testing.T, srgb: bool) -> u64 {
	mesh, mesh_err := meshes.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, asset.Error.None)
	defer meshes.destroy(&mesh)

	image, tga_err := targa.load("assets/textures/pbr_base.tga")
	testing.expect_value(t, tga_err, asset.Error.None)
	defer delete(image.pixels)

	color_space := texture.Color_Space.Encoded_Bytes
	if srgb {
		color_space = .Srgb
	}
	tex, tex_err := texture.init(image.width, image.height, image.pixels, .Tiled_4x4, color_space)
	testing.expect_value(t, tex_err, texture.Error.None)
	defer texture.destroy(&tex)

	fb, fb_err := framebuffer.init(640, 480)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	camera := cameras.Camera {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	ok := scene_diffuse(&fb, &mesh, &tex, camera, &shadow, &prepared, true)
	testing.expect(t, ok, "render ok")
	return gate_checksum(fb.color)
}

@(test)
test_m4_gate_diffuse_baseline_checksum :: proc(t: ^testing.T) {
	// Encoded bytes, no sRGB decode.
	testing.expect_value(t, render_diffuse_variant(t, false), u64(0xa67d2cd1c07d52a4))
}

@(test)
test_m4_gate_diffuse_srgb_checksum :: proc(t: ^testing.T) {
	testing.expect_value(t, render_diffuse_variant(t, true), u64(0x7cd70c3b974807f5))
}
