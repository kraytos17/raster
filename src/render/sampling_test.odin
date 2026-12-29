package render

import "core:slice"
import "core:testing"
import environments "src:environment"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import "src:texture"
import "src:tiled"
import "src:vmath"

@(private = "file")
white_material :: proc(roughness: f32) -> pbr.Material {
	material := pbr.material_default()
	material.perceptual_roughness = roughness
	return material
}

// G of the metallic-roughness map scales roughness, B metalness.
@(test)
test_metallic_roughness_map_scales_the_factors :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFB08050)
	defer texture.destroy(&base)
	rough_dielectric := make_solid_texture(t, 0xFF00FF00, .Encoded_Bytes)
	defer texture.destroy(&rough_dielectric)
	smooth_metal := make_solid_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer texture.destroy(&smooth_metal)
	factors := white_material(1)
	factors.metallic = 1

	rough := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Metallic_Roughness = &rough_dielectric} }, factors)
	defer framebuffer.destroy(&rough)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base, .Metallic_Roughness = &smooth_metal} }
	metal := render_pbr(t, &mesh, textures, factors)
	defer framebuffer.destroy(&metal)
	testing.expect(t, !same_color(rough, metal), "the map has no effect")

	// G = 0 and B = 1 is the same as those factors with no map.
	equivalent := factors
	equivalent.perceptual_roughness = 0
	bare := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, equivalent)
	defer framebuffer.destroy(&bare)
	testing.expect(t, same_color(bare, metal), "map differs from the equal factors")
	expect_tiled_matches_serial(t, metal, &mesh, textures, factors)
}

@(test)
test_tilted_normal_map_steers_the_light :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFF336699)
	defer texture.destroy(&base)
	tilted := make_solid_texture(t, 0xFFFF8080, .Encoded_Bytes)
	defer texture.destroy(&tilted)
	factors := white_material(1)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base, .Normal = &tilted} }

	plain := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, factors)
	defer framebuffer.destroy(&plain)
	mapped := render_pbr(t, &mesh, textures, factors)
	defer framebuffer.destroy(&mapped)
	testing.expect(t, !same_color(mapped, plain), "the map has no effect")
	expect_tiled_matches_serial(t, mapped, &mesh, textures, factors)
}

// A (128, 128, 255) map perturbs too little to move a single bit.
@(test)
test_flat_normal_map_reproduces_the_unmapped_frame :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFF336699, .Encoded_Bytes)
	defer texture.destroy(&base)
	flat := make_solid_texture(t, 0xFF8080FF, .Encoded_Bytes)
	defer texture.destroy(&flat)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base, .Normal = &flat} }

	plain := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, {}, shading = .Diffuse)
	defer framebuffer.destroy(&plain)
	mapped := render_pbr(t, &mesh, textures, {}, shading = .Diffuse)
	defer framebuffer.destroy(&mapped)
	testing.expect(t, same_color(mapped, plain), "color")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "depth")
	expect_tiled_matches_serial(t, plain, &mesh, textures, {}, shading = .Diffuse)
}

// A uniform 102 grey irradiance map with black specular is exactly the flat
// ambient fill.
@(test)
test_flat_environment_reproduces_the_ambient_fill :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFF336699)
	defer texture.destroy(&base)
	grey := make_solid_texture(t, 0xFF666666, .Encoded_Bytes)
	defer texture.destroy(&grey)
	black := make_solid_texture(t, 0xFF000000, .Encoded_Bytes)
	defer texture.destroy(&black)
	environment: environments.Ibl
	irradiance_err, specular_err: texture.Error
	environment.irradiance, irradiance_err = environments.init(&grey)
	environment.specular, specular_err = environments.init(&black)
	testing.expect_value(t, irradiance_err, texture.Error.None)
	testing.expect_value(t, specular_err, texture.Error.None)
	defer environments.destroy_ibl(&environment)
	factors := white_material(1)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base}, environment = &environment }

	plain := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, factors)
	defer framebuffer.destroy(&plain)
	lit := render_pbr(t, &mesh, textures, factors)
	defer framebuffer.destroy(&lit)
	testing.expect(t, same_color(lit, plain), "color")
	testing.expect(t, slice.equal(lit.depth, plain.depth), "depth")
	expect_tiled_matches_serial(t, plain, &mesh, textures, factors)
}

// Both a second UV set and a texture transform move sampling from the white
// texel to the black one.
@(test)
test_uv_set_and_uv_transform_select_the_texel :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
		append(&mesh.uv1s, vmath.Vec2{0.75, 0})
	}
	stripes, err := texture.init(2, 1, []u32{0xFFFFFFFF, 0xFF000000}, .Row_Major, .Srgb)
	testing.expect_value(t, err, texture.Error.None)
	defer texture.destroy(&stripes)
	plain := white_material(0.9)
	second_set := plain
	second_set.texcoords[.Base_Color] = 1
	shifted := plain
	shifted.transforms[.Base_Color] = {
		offset = {0.5, 0},
		scale  = {1, 1},
	}

	white := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &stripes} }, plain)
	defer framebuffer.destroy(&white)
	for material, i in ([]pbr.Material{second_set, shifted}) {
		for shading in ([]shade.Shading{.Pbr, .Diffuse}) {
			fb := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &stripes} }, material, shading = shading)
			defer framebuffer.destroy(&fb)
			testing.expectf(
				t,
				red(center_pixel(fb)) * 2 < red(center_pixel(white)),
				"case %d %v: %08x",
				i,
				shading,
				center_pixel(fb),
			)
		}
	}
}
