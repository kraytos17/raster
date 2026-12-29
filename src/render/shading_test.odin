package render

import "core:testing"
import "src:framebuffer"
import "src:gltf"
import materials "src:material"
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

// Each material extension changes the shaded sphere, and tiled rendering agrees.
@(test)
test_material_extensions_change_shading_in_serial_and_tiled :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFB08050)
	defer texture.destroy(&base)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base} }
	plain_material := white_material(0.3)
	plain := render_pbr(t, &mesh, textures, plain_material)
	defer framebuffer.destroy(&plain)

	names := [?]string{"clearcoat", "sheen", "iridescence", "anisotropy"}
	variants: [len(names)]pbr.Material
	for &material in variants {
		material = plain_material
	}
	variants[0].clearcoat, variants[0].clearcoat_roughness = 1, 0.3
	variants[1].sheen_color_factor, variants[1].sheen_roughness_factor = {1, 1, 1}, 0.5
	variants[2].iridescence, variants[2].iridescence_ior = 1, 1.3
	variants[2].iridescence_thickness_maximum = 400
	variants[3].anisotropy = 1

	for material, i in variants {
		fb := render_pbr(t, &mesh, textures, material)
		defer framebuffer.destroy(&fb)
		testing.expectf(t, !same_color(fb, plain), "%s leaves the frame unchanged", names[i])
		expect_tiled_matches_serial(t, fb, &mesh, textures, material)
	}
}

// The clear coat reflects the environment at its own roughness.
@(test)
test_clearcoat_environment_reflection_follows_coat_roughness :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	loaded, load_err := materials.load("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, nil)
	defer materials.destroy(&loaded)
	base := make_solid_texture(t, 0xFFB08050)
	defer texture.destroy(&base)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base}, environment = &loaded.environment }
	smooth := white_material(0.55)
	smooth.env_specular_scale = 1
	smooth.clearcoat, smooth.clearcoat_roughness = 1, 0.05
	rough := smooth
	rough.clearcoat_roughness = 1

	smooth_frame := render_pbr(t, &mesh, textures, smooth)
	defer framebuffer.destroy(&smooth_frame)
	rough_frame := render_pbr(t, &mesh, textures, rough)
	defer framebuffer.destroy(&rough_frame)
	testing.expect(t, !same_color(smooth_frame, rough_frame), "coat roughness has no effect")
	expect_tiled_matches_serial(t, smooth_frame, &mesh, textures, smooth)
}

// Less specular reflectance, by factor or by an IOR of air, dims the highlight.
@(test)
test_lower_dielectric_specular_dims_the_highlight :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base} }
	full := white_material(0.1)
	quarter := full
	quarter.specular_factor = 0.25
	full.specular_factor = 1
	air := white_material(0.1)
	air.ior = 1
	default_ior := white_material(0.1)

	cases := [?]struct {
		name:            string,
		strong, reduced: pbr.Material,
	}{{"specular factor", full, quarter}, {"ior", default_ior, air}}
	for c in cases {
		strong := render_pbr(t, &mesh, textures, c.strong)
		defer framebuffer.destroy(&strong)
		reduced := render_pbr(t, &mesh, textures, c.reduced)
		defer framebuffer.destroy(&reduced)
		peak := 0
		for pixel, i in strong.color {
			if red(pixel) > red(strong.color[peak]) {
				peak = i
			}
		}
		testing.expectf(
			t,
			red(reduced.color[peak]) < red(strong.color[peak]),
			"%s: %08x vs %08x",
			c.name,
			reduced.color[peak],
			strong.color[peak],
		)
	}
}

// A black specular colour, or no strength in the alpha channel, takes the reflection
// away, the same as a factor of 0. The strength map's colour plays no part.
@(test)
test_black_specular_texels_reflect_nothing :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFF404040)
	defer texture.destroy(&base)
	black_colour := make_solid_texture(t, 0xFF000000)
	defer texture.destroy(&black_colour)
	no_strength := make_solid_texture(t, 0x00FFFFFF, .Encoded_Bytes)
	defer texture.destroy(&no_strength)
	full_strength := make_solid_texture(t, 0xFF000000, .Encoded_Bytes)
	defer texture.destroy(&full_strength)

	full := white_material(0.2)
	none := full
	none.specular_color_factor = {}
	shiny := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, full)
	defer framebuffer.destroy(&shiny)
	matte := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, none)
	defer framebuffer.destroy(&matte)
	testing.expect(t, !same_color(shiny, matte), "the highlight counts for something")

	maps := [?]tiled.Pbr_Scene_Textures {
		{ slots = #partial {.Base_Color = &base, .Specular_Color = &black_colour} },
		{ slots = #partial {.Base_Color = &base, .Specular = &no_strength} },
	}
	for textures in maps {
		mapped := render_pbr(t, &mesh, textures, full)
		defer framebuffer.destroy(&mapped)
		testing.expect(t, same_color(mapped, matte))
	}
	strong := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Specular = &full_strength} }, full)
	defer framebuffer.destroy(&strong)
	testing.expect(t, same_color(strong, shiny), "black colour in the strength map")
}

@(test)
test_unlit_ignores_every_lighting_input :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFB08050)
	defer texture.destroy(&base)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base} }
	dull := white_material(0.1)
	dull.unlit = true
	metal := pbr.Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		metallic              = 1,
		perceptual_roughness  = 1,
		unlit                 = true,
	}
	lit := dull
	lit.unlit = false

	a := render_pbr(t, &mesh, textures, dull)
	defer framebuffer.destroy(&a)
	b := render_pbr(t, &mesh, textures, metal)
	defer framebuffer.destroy(&b)
	c := render_pbr(t, &mesh, textures, lit)
	defer framebuffer.destroy(&c)
	testing.expect(t, same_color(a, b), "unlit depends on lighting inputs")
	testing.expect(t, !same_color(a, c), "unlit looks lit")
}

// A directional light equal to the default sun changes nothing; an extra point
// light adds light.
@(test)
test_authored_lights_replace_the_sun_and_add_punctual_light :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	material := white_material(0.25)
	sun := gltf.Light {
		kind      = .Directional,
		color     = {1, 1, 1},
		intensity = shade.SCENE_SUN_SCALE,
		direction = vmath.normalize(vmath.Vec3{0, -3, -4}),
	}
	point := gltf.Light {
		kind      = .Point,
		color     = {1, 1, 1},
		intensity = 100,
		position  = {0, 5, 0},
	}
	sun_only := [?]gltf.Light{sun}
	with_point := [?]gltf.Light{sun, point}
	point_only := [?]gltf.Light{point}

	render_lit :: proc(
		t: ^testing.T,
		mesh: ^meshes.Mesh,
		base: ^texture.Texture,
		material: pbr.Material,
		lights: []gltf.Light,
	) -> framebuffer.Framebuffer {
		return render_pbr(t, mesh, { slots = #partial {.Base_Color = base}, lights = lights }, material)
	}
	default_sun := render_lit(t, &mesh, &base, material, nil)
	defer framebuffer.destroy(&default_sun)
	authored := render_lit(t, &mesh, &base, material, sun_only[:])
	defer framebuffer.destroy(&authored)
	added := render_lit(t, &mesh, &base, material, with_point[:])
	defer framebuffer.destroy(&added)
	sunless := render_lit(t, &mesh, &base, material, point_only[:])
	defer framebuffer.destroy(&sunless)

	testing.expect(t, same_color(default_sun, authored), "authored sun differs from default")
	sums: [3]u32
	for pixel, i in authored.color {
		sums[0] += red(pixel)
		sums[1] += red(added.color[i])
		sums[2] += red(sunless.color[i])
	}
	testing.expectf(t, sums[1] > sums[0], "point light adds nothing: %v", sums)
	testing.expectf(t, sums[2] < sums[1], "point lights alone keep the default sun: %v", sums)
}

// A transmissive surface shows the frame behind it; without that copy it stays
// opaque.
@(test)
test_transmission_shows_the_background_copy :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	background := make_solid_texture(t, 0xFFFF0000, .Encoded_Bytes)
	defer texture.destroy(&background)
	plain := white_material(0.25)
	glass := plain
	glass.transmission = 1

	opaque := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, plain)
	defer framebuffer.destroy(&opaque)
	unbound := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, glass)
	defer framebuffer.destroy(&unbound)
	seen := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base}, background = &background }, glass)
	defer framebuffer.destroy(&seen)

	testing.expect(t, same_color(opaque, unbound), "no background copy must render opaque")
	pixel := center_pixel(seen)
	testing.expectf(t, red(pixel) > 2 * green(pixel), "red background not seen: %08x", pixel)
}

// What light passes through, the surface does not also scatter back: in front of
// black, glass keeps only its reflections.
@(test)
test_transmissive_surfaces_scatter_no_diffuse_light :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	background := make_solid_texture(t, 0xFF000000, .Encoded_Bytes)
	defer texture.destroy(&background)
	glass := white_material(0.8)
	glass.transmission = 1

	opaque := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, white_material(0.8))
	defer framebuffer.destroy(&opaque)
	seen := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base}, background = &background }, glass)
	defer framebuffer.destroy(&seen)
	lit, through := int(red(center_pixel(opaque))), int(red(center_pixel(seen)))
	testing.expectf(t, through * 3 < lit, "glass %d, opaque %d", through, lit)
}

// A volume absorbs along its thickness: the deeper, the more of the attenuation
// colour. A thin wall absorbs nothing.
@(test)
test_thicker_volumes_tint_what_is_behind_them :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	background := make_solid_texture(t, 0xFFFFFFFF, .Encoded_Bytes)
	defer texture.destroy(&background)
	glass := white_material(0.25)
	glass.transmission = 1
	glass.attenuation_color = {1, 0.25, 0.25}
	glass.attenuation_distance = 0.5

	greens: [3]int
	reds: [3]int
	for thickness, i in ([]f32{0, 0.25, 2}) {
		glass.thickness = thickness
		fb := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base}, background = &background }, glass)
		defer framebuffer.destroy(&fb)
		reds[i], greens[i] = int(red(center_pixel(fb))), int(green(center_pixel(fb)))
	}
	testing.expectf(t, abs(reds[0] - greens[0]) <= 1, "thin wall is tinted: %v %v", reds, greens)
	testing.expectf(t, greens[1] < greens[0] && greens[2] < greens[1], "greens %v", greens)
}

@(test)
test_emissive_factor_adds_only_its_colour :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	plain := white_material(0.9)
	glowing := plain
	glowing.emissive = {1, 0, 0}

	control := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, plain)
	defer framebuffer.destroy(&control)
	emissive := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, glowing)
	defer framebuffer.destroy(&emissive)
	before, after := center_pixel(control), center_pixel(emissive)
	testing.expectf(t, red(after) > red(before), "%08x -> %08x", before, after)
	testing.expect_value(t, green(after), green(before))
	testing.expect_value(t, blue(after), blue(before))
}

@(test)
test_occlusion_map_darkens_by_its_strength :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	black := make_solid_texture(t, 0xFF000000, .Encoded_Bytes)
	defer texture.destroy(&black)
	unused := white_material(0.9)
	occluded := unused
	occluded.occlusion_strength = 1

	control := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, unused)
	defer framebuffer.destroy(&control)
	dark := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Occlusion = &black} }, occluded)
	defer framebuffer.destroy(&dark)
	ignored := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Occlusion = &black} }, unused)
	defer framebuffer.destroy(&ignored)

	testing.expect(t, green(center_pixel(dark)) < green(center_pixel(control)), "not darkened")
	testing.expect_value(t, center_pixel(ignored), center_pixel(control))
}

// The pinned fill keeps a face-on grey surface's brightness; shadows only darken.
@(test)
test_shadows_darken_the_receiver_and_keep_the_ambient_fill :: proc(t: ^testing.T) {
	base := make_solid_texture(t, 0xFF808080)
	defer texture.destroy(&base)
	textures := tiled.Pbr_Scene_Textures { slots = #partial {.Base_Color = &base} }
	material := white_material(1)

	face_on := make_test_triangle({0, 0.6, 0.8})
	defer meshes.destroy(&face_on)
	face_frame := render_pbr(t, &face_on, textures, material, face_camera())
	defer framebuffer.destroy(&face_frame)
	testing.expect_value(t, center_pixel(face_frame), u32(0xFF646464))

	scene := make_test_shadow_scene()
	defer meshes.destroy(&scene)
	shadowed := render_pbr(t, &scene, textures, material, face_camera(), true)
	defer framebuffer.destroy(&shadowed)
	lit := render_pbr(t, &scene, textures, material, face_camera())
	defer framebuffer.destroy(&lit)
	changed := expect_shadow_darkens(t, shadowed, lit)
	testing.expectf(t, changed > 20, "shadow covers only %d pixels", changed)
	expect_tiled_matches_serial(t, shadowed, &scene, textures, material, face_camera(), true)
}

// The clearcoat map's blue channel scales the coat, so a map with none of it
// removes the coat whatever its other channels hold.
@(test)
test_clearcoat_map_scales_the_coat :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer meshes.destroy(&mesh)
	base := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&base)
	no_coat := make_solid_texture(t, 0xFFFFFF00, .Encoded_Bytes)
	defer texture.destroy(&no_coat)
	full_coat := make_solid_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer texture.destroy(&full_coat)
	coated := white_material(0.9)
	coated.clearcoat, coated.clearcoat_roughness = 1, 0.5
	uncoated := coated
	uncoated.clearcoat = 0

	control := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base} }, uncoated)
	defer framebuffer.destroy(&control)
	none := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Clearcoat = &no_coat} }, coated)
	defer framebuffer.destroy(&none)
	full := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &base, .Clearcoat = &full_coat} }, coated)
	defer framebuffer.destroy(&full)
	testing.expect_value(t, center_pixel(none), center_pixel(control))
	testing.expect(t, center_pixel(full) != center_pixel(control), "coat map removes the coat")
}
