package render

import "core:testing"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:render/anchor"
import "src:shade"
import "src:texture"
import "src:tiled"
import "src:vmath"

@(private = "file")
white_material :: proc() -> pbr.Material {
	material := pbr.material_default()
	material.perceptual_roughness = 0.9
	return material
}

@(test)
test_only_double_sided_backfaces_cast_shadows :: proc(t: ^testing.T) {
	mesh := make_test_shadow_scene()
	defer meshes.destroy(&mesh)
	// The occluder keeps only the winding that faces away from the sun.
	resize(&mesh.indices, 12)
	copy(mesh.indices[6:], []u32{3, 5, 4, 3, 6, 5})
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)

	for double_sided in ([]bool{false, true}) {
		material := white_material()
		material.double_sided = double_sided
		shadowed := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, material, face_camera(), true)
		defer framebuffer.destroy(&shadowed)
		lit := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, material, face_camera())
		defer framebuffer.destroy(&lit)
		changed := expect_shadow_darkens(t, shadowed, lit)
		testing.expectf(
			t,
			double_sided ? changed > 20 : changed == 0,
			"double sided %v: %d pixels in shadow",
			double_sided,
			changed,
		)
	}
}

@(test)
test_double_sided_material_renders_the_backface_with_a_flipped_normal :: proc(t: ^testing.T) {
	front := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&front)
	back := make_test_triangle({0, 0, 1}, false)
	defer meshes.destroy(&back)
	back.indices[1], back.indices[2] = 2, 1
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	single := white_material()
	double := single
	double.double_sided = true

	culled := render_pbr(t, &back, { slots = #partial {.Base_Color = &base} }, single)
	defer framebuffer.destroy(&culled)
	behind := render_pbr(t, &back, { slots = #partial {.Base_Color = &base} }, double)
	defer framebuffer.destroy(&behind)
	ahead := render_pbr(t, &front, { slots = #partial {.Base_Color = &base} }, double)
	defer framebuffer.destroy(&ahead)

	testing.expect_value(t, center_pixel(culled), u32(tiled.SCENE_CLEAR_COLOR))
	testing.expect(t, center_pixel(behind) != u32(tiled.SCENE_CLEAR_COLOR), "backface missing")
	testing.expect(t, center_pixel(behind) != center_pixel(ahead), "normal not flipped")
}

@(test)
test_vertex_color_tints_both_shading_modes :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	red_vertex := vmath.Vec4{1, 0, 0, 1}
	append(&mesh.colors, red_vertex, red_vertex, red_vertex)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)

	for shading in ([]shade.Shading{.Pbr, .Diffuse}) {
		fb := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, white_material(), shading = shading)
		defer framebuffer.destroy(&fb)
		pixel := center_pixel(fb)
		testing.expectf(
			t,
			red(pixel) > green(pixel) + 40 && red(pixel) > blue(pixel) + 40,
			"%v: %08x is not red",
			shading,
			pixel,
		)
	}
}

// Alpha comes from the texture and the factor alike; below the cutoff the pixel
// is not drawn.
@(test)
test_masked_pixels_below_the_cutoff_are_discarded :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	cases := [?]struct {
		texel:   u32,
		alpha:   f32,
		visible: bool,
	}{{0x00FFFFFF, 1, false}, {0xFFFFFFFF, 1, true}, {0xFFFFFFFF, 0.25, false}}
	for c in cases {
		base := make_solid_texture(t, c.texel)
		defer texture.destroy(&base)
		material := white_material()
		material.alpha_mode = .Mask
		material.alpha_cutoff = 0.5
		material.alpha = c.alpha
		for shading in ([]shade.Shading{.Pbr, .Diffuse}) {
			fb := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, material, shading = shading)
			defer framebuffer.destroy(&fb)
			testing.expectf(
				t,
				(center_pixel(fb) != u32(tiled.SCENE_CLEAR_COLOR)) == c.visible,
				"texel %08x alpha %v %v: %08x",
				c.texel,
				c.alpha,
				shading,
				center_pixel(fb),
			)
		}
	}
}

// Each blended layer brightens what is behind it; a fully transparent one leaves
// it alone.
@(test)
test_blended_layers_stack_over_the_clear_color :: proc(t: ^testing.T) {
	single := make_test_triangle({0, 0, 1}, false)
	defer meshes.destroy(&single)
	double := make_test_triangle({0, 0, 1}, false)
	defer meshes.destroy(&double)
	for position in single.positions {
		append(&double.positions, position * 0.9 + vmath.Vec3{0, 0, 0.5})
		append(&double.normals, vmath.Vec3{0, 0, 1})
		append(&double.uvs, vmath.Vec2{0.5, 0.5})
	}
	append(&double.indices, 3, 4, 5)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	half := white_material()
	half.alpha_mode = .Blend
	half.alpha = 0.5

	for shading in ([]shade.Shading{.Pbr, .Diffuse}) {
		one := render_pbr(t, &single, { slots = #partial {.Base_Color = &base} }, half, shading = shading)
		defer framebuffer.destroy(&one)
		two := render_pbr(t, &double, { slots = #partial {.Base_Color = &base} }, half, shading = shading)
		defer framebuffer.destroy(&two)
		clear_red := red(tiled.SCENE_CLEAR_COLOR)
		testing.expectf(t, red(center_pixel(one)) > clear_red, "%v: one layer", shading)
		testing.expectf(
			t,
			red(center_pixel(two)) > red(center_pixel(one)),
			"%v: second layer",
			shading,
		)
	}

	invisible := half
	invisible.alpha = 0
	fb := render_pbr(t, &double, { slots = #partial {.Base_Color = &base} }, invisible)
	defer framebuffer.destroy(&fb)
	testing.expect_value(t, center_pixel(fb), u32(tiled.SCENE_CLEAR_COLOR))

	// The same stacking in linear light on an HDR frame.
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2))
	defer tiled.renderer_destroy(&renderer)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base} }
	linear: [2]f32
	for mesh, i in ([]^meshes.Mesh{&single, &double}) {
		hdr, err := framebuffer.init_ex(64, 64, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&hdr)
		ok := tiled.draw_mesh(
			&hdr,
			{mesh, textures, half, nil},
			anchor.CAMERA,
			&renderer.state,
			{.Pbr, false, true, 0, 0, nil},
		)
		testing.expect(t, ok, "hdr render")
		linear[i] = hdr.hdr[32 * 64 + 32][0]
	}
	testing.expectf(t, linear[0] > 0 && linear[1] > linear[0], "linear stacking: %v", linear)
}
