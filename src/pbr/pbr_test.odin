package pbr

import "core:math"
import "core:testing"
import "src:vmath"

@(test)
test_octahedral_encode_axes_and_center :: proc(t: ^testing.T) {
	at :: proc(x, y, z: f32) -> vmath.Vec2 {
		return octahedral_encode({x, y, z})
	}
	testing.expect_value(t, at(0, 0, 1), vmath.Vec2{0.5, 0.5})
	testing.expect_value(t, at(1, 0, 0), vmath.Vec2{1, 0.5})
	testing.expect_value(t, at(-1, 0, 0), vmath.Vec2{0, 0.5})
	testing.expect_value(t, at(0, 1, 0), vmath.Vec2{0.5, 1})
	testing.expect_value(t, at(0, -1, 0), vmath.Vec2{0.5, 0})
	testing.expect_value(t, at(0, 0, -1), vmath.Vec2{1, 1})
	testing.expect_value(t, at(0, 0, 0), vmath.Vec2{0.5, 0.5})

	folded := at(0, -0.70710678, -0.70710678)
	testing.expect(t, folded.x >= 0 && folded.x <= 1, "folded x in unit square")
	testing.expect(t, folded.y >= 0 && folded.y <= 1, "folded y in unit square")

	unfolded := at(0.70710678, 0, 0.70710678)
	testing.expect_value(t, unfolded.x, f32(0.75))
	testing.expect_value(t, unfolded.y, f32(0.5))
}

// A retroreflective surface lit from where it is seen from shines back there, and
// gives up the usual mirror highlight.
@(test)
test_retroreflection_sends_light_back_where_it_came_from :: proc(t: ^testing.T) {
	normal := vmath.Vec3{0, 0, 1}
	view := vmath.Vec3{0.6, 0, 0.8}
	mirror := vmath.Vec3{-0.6, 0, 0.8}
	plain := material_default()
	plain.perceptual_roughness = 0.3
	retro := plain
	retro.retroreflection = 1

	back := evaluate_brdf(plain, normal, view, view)
	testing.expect(t, evaluate_brdf(retro, normal, view, view).x > 2 * back.x)
	glint := evaluate_brdf(plain, normal, view, mirror)
	testing.expect(t, evaluate_brdf(retro, normal, view, mirror).x < 0.5 * glint.x)
}

// A specular colour above 1 is kept until the reflectance it gives reaches 1.
@(test)
test_specular_colour_raises_reflectance_up_to_one :: proc(t: ^testing.T) {
	material := material_default()
	material.specular_color_factor = {4, 100, 0.5}
	tint := specular_tint(material)
	testing.expect_value(t, tint, vmath.Vec3{4, 25, 0.5})
}

@(test)
test_env_specular_lod_selects_by_roughness :: proc(t: ^testing.T) {
	testing.expect_value(t, env_specular_lod(0, 7), f32(0))
	testing.expect_value(t, env_specular_lod(f32(1) / f32(6), 7), f32(1))
	testing.expect_value(t, env_specular_lod(0.5, 7), f32(3))
	testing.expect_value(t, env_specular_lod(1, 7), f32(6))
	testing.expect_value(t, env_specular_lod(2, 7), f32(6))
	testing.expect_value(t, env_specular_lod(-1, 7), f32(0))
	testing.expect_value(t, env_specular_lod(1, 0), f32(0))
}

@(test)
test_split_sum_dfg_reference_points :: proc(t: ^testing.T) {
	smooth_normal := integrate_brdf_approx(1, 0)
	testing.expect(t, math.abs(smooth_normal.x - 0.99412708) < 1.0e-6, "smooth normal A")
	testing.expect(t, math.abs(smooth_normal.y - 0.00587292) < 1.0e-6, "smooth normal B")

	rough_normal := integrate_brdf_approx(1, 1)
	testing.expect(t, math.abs(rough_normal.x - 0.4524) < 1.0e-6, "rough normal A")
	testing.expect_value(t, rough_normal.y, f32(0))
	testing.expect(t, rough_normal.x < smooth_normal.x, "roughness lowers A at normal")

	grazing := integrate_brdf_approx(0, 0.5)
	testing.expect(t, grazing.x >= 0 && grazing.y >= 0, "grazing finite non-negative")
	testing.expect(t, grazing.y > smooth_normal.y, "grazing B above normal B")

	testing.expect_value(t, integrate_brdf_approx(2, -1), smooth_normal)

	a: f32 = 0.8
	b: f32 = 0.6
	c: f32 = 0.4
	result := apply_split_sum_specular({a, b, c}, {0.04, 0.5, 1.0}, {0.7, 0.1}, 0.5)
	testing.expect_value(t, result.x, a * (f32(0.04) * f32(0.7) + f32(0.1)) * f32(0.5))
	testing.expect_value(t, result.y, b * (f32(0.5) * f32(0.7) + f32(0.1)) * f32(0.5))
	testing.expect_value(t, result.z, c * (f32(1.0) * f32(0.7) + f32(0.1)) * f32(0.5))
	testing.expect_value(
		t,
		apply_split_sum_specular({1, 1, 1}, {0.04, 0.04, 0.04}, smooth_normal, 0),
		vmath.Vec3{},
	)

	smooth_specular := apply_split_sum_specular({1, 1, 1}, {0.04, 0.04, 0.04}, smooth_normal)
	rough_specular := apply_split_sum_specular({1, 1, 1}, {0.04, 0.04, 0.04}, rough_normal)
	testing.expect(t, smooth_specular.x > rough_specular.x, "smooth brighter than rough")
	testing.expect(t, rough_specular.x >= 0, "rough specular non-negative")
}

@(test)
test_clearcoat_split_sum_hand_case :: proc(t: ^testing.T) {
	a: f32 = 0.8
	b: f32 = 0.6
	c: f32 = 0.4
	result := apply_coat_specular_irradiance({a, b, c}, {0.7, 0.1}, 0.5, 2)
	coat_term := f32(0.04) * f32(0.7) + f32(0.1)
	testing.expect_value(t, result.x, a * coat_term * f32(2) * f32(0.5))
	testing.expect_value(t, result.y, b * coat_term * f32(2) * f32(0.5))
	testing.expect_value(t, result.z, c * coat_term * f32(2) * f32(0.5))
	testing.expect_value(
		t,
		apply_coat_specular_irradiance({1, 1, 1}, {0.5, 0.25}, 0),
		vmath.Vec3{},
	)
}

@(test)
test_ggx_ndf_finite_positive_peak_at_normal :: proc(t: ^testing.T) {
	alpha: f32 = 0.5
	at_normal := ggx_distribution(1, alpha)
	testing.expect(t, !math.is_nan(at_normal) && !math.is_inf(at_normal), "finite")
	testing.expect_value(t, at_normal, 1 / (f32(math.PI) * alpha * alpha))
	testing.expect(t, ggx_distribution(0.5, alpha) < at_normal, "falls off away from normal")
	testing.expect(t, ggx_distribution(0, alpha) > 0, "positive at grazing")

	testing.expect_value(t, perceptual_roughness_to_alpha(0), MINIMUM_ALPHA)
	testing.expect_value(t, perceptual_roughness_to_alpha(1), f32(1))
	testing.expect_value(t, perceptual_roughness_to_alpha(2), f32(1))
	testing.expect_value(t, perceptual_roughness_to_alpha(-1), MINIMUM_ALPHA)
}

@(test)
test_smith_visibility_normal_limit :: proc(t: ^testing.T) {
	alpha: f32 = 0.5
	expected := f32(0.5) / (f32(2) * math.sqrt(f32(1)))
	testing.expect_value(t, smith_ggx_correlated_visibility(1, 1, alpha), expected)
	testing.expect_value(t, smith_ggx_correlated_visibility(0, 1, alpha), f32(0))
	testing.expect_value(t, smith_ggx_correlated_visibility(1, 0, alpha), f32(0))
	grazing := smith_ggx_correlated_visibility(1e-5, 0.8, alpha)
	testing.expect(t, !math.is_nan(grazing) && grazing >= 0, "grazing finite non-negative")
}

@(test)
test_schlick_fresnel_limits :: proc(t: ^testing.T) {
	f0: f32 = 0.04
	testing.expect_value(t, fresnel_schlick(f0, 1), f0)
	testing.expect_value(t, fresnel_schlick(f0, 0), f32(1))
	testing.expect(t, fresnel_schlick(f0, 0.5) > f0, "above f0 at half angle")
	testing.expect_value(t, fresnel_schlick(f0, -2), f32(1))
	testing.expect_value(t, fresnel_schlick(f0, 2), f0)
}

@(test)
test_metallic_workflow_partitions_energy :: proc(t: ^testing.T) {
	base := vmath.Vec3{0.8, 0.4, 0.2}
	dielectric := make_metallic_roughness(base, 0, 0.5)
	testing.expect_value(t, dielectric.f0, vmath.Vec3{0.04, 0.04, 0.04})
	testing.expect_value(t, dielectric.diffuse_color, base)
	testing.expect_value(t, dielectric.alpha, f32(0.25))

	metal := make_metallic_roughness(base, 1, 0.5)
	testing.expect_value(t, metal.f0, base)
	testing.expect_value(t, metal.diffuse_color, vmath.Vec3{})

	half := make_metallic_roughness(base, 0.5, 0.5)
	testing.expect_value(
		t,
		half.f0,
		vmath.Vec3 {
			f32(0.04) * f32(0.5) + base.x * f32(0.5),
			f32(0.04) * f32(0.5) + base.y * f32(0.5),
			f32(0.04) * f32(0.5) + base.z * f32(0.5),
		},
	)
	testing.expect_value(
		t,
		half.diffuse_color,
		vmath.Vec3{base.x * f32(0.5), base.y * f32(0.5), base.z * f32(0.5)},
	)
}

@(test)
test_ggx_direct_brdf_finite_and_reciprocal :: proc(t: ^testing.T) {
	material := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {0.65, 0.32, 0.12},
		metallic              = 0.35,
		perceptual_roughness  = 0.42,
	}
	normal := vmath.Vec3{0, 0, 1}
	view := vmath.normalize(vmath.Vec3{0.2, 0.1, 1})
	light := vmath.normalize(vmath.Vec3{-0.3, 0.4, 1})

	forward := evaluate_brdf(material, normal, view, light)
	reversed := evaluate_brdf(material, normal, light, view)
	testing.expect(t, !math.is_nan(forward.x) && !math.is_inf(forward.x), "finite")
	testing.expect_value(t, forward, reversed)

	backface := evaluate_direct(material, normal, view, {0, 0, -1})
	testing.expect_value(t, backface, vmath.Vec3{})
}

@(test)
test_white_dielectric_normal_incidence_hand_case :: proc(t: ^testing.T) {
	material := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		metallic              = 0,
		perceptual_roughness  = 1,
	}
	normal := vmath.Vec3{0, 0, 1}
	brdf := evaluate_brdf(material, normal, normal, normal)
	expected := f32(0.97) / f32(math.PI)
	testing.expect(t, math.abs(brdf.x - expected) < 1.0e-7, "x")
	testing.expect(t, math.abs(brdf.y - expected) < 1.0e-7, "y")
	testing.expect(t, math.abs(brdf.z - expected) < 1.0e-7, "z")
}

@(test)
test_white_dielectric_clearcoat_hand_case :: proc(t: ^testing.T) {
	coated := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		metallic              = 0,
		perceptual_roughness  = 1,
		clearcoat             = 1,
		clearcoat_roughness   = 1,
	}
	normal := vmath.Vec3{0, 0, 1}
	brdf := evaluate_brdf(coated, normal, normal, normal)
	expected := f32(0.9412) / f32(math.PI)
	testing.expect(t, math.abs(brdf.x - expected) < 1.0e-7, "x")
	testing.expect(t, math.abs(brdf.y - expected) < 1.0e-7, "y")
	testing.expect(t, math.abs(brdf.z - expected) < 1.0e-7, "z")

	// Zero coat leaves the uncoated BRDF bit-identical.
	plain := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {0.65, 0.32, 0.12},
		metallic              = 0.35,
		perceptual_roughness  = 0.42,
	}
	uncoated := plain
	uncoated.clearcoat = 0
	uncoated.clearcoat_roughness = 0
	view := vmath.normalize(vmath.Vec3{0.2, 0.1, 1})
	light := vmath.normalize(vmath.Vec3{-0.3, 0.4, 1})
	testing.expect_value(
		t,
		evaluate_brdf(uncoated, normal, view, light),
		evaluate_brdf(plain, normal, view, light),
	)
}

@(test)
test_textured_factors_combine_with_data_channels :: proc(t: ^testing.T) {
	factors := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 0.5, 0.25},
		metallic              = 0.5,
		perceptual_roughness  = 0.8,
	}
	base_linear := vmath.Vec3{0.5, 0.25, 1}
	mr_linear := vmath.Vec3{0, 0.5, 1} // R ignored, G roughness, B metallic

	resolved := resolve_textured_material(factors, base_linear, mr_linear, true)
	testing.expect_value(t, resolved.base_color, vmath.Vec3{0.5, 0.125, 0.25})
	testing.expect_value(t, resolved.metallic, f32(0.5))
	testing.expect_value(t, resolved.perceptual_roughness, f32(0.4))

	no_map := resolve_textured_material(factors, base_linear, mr_linear, false)
	testing.expect_value(t, no_map.metallic, f32(0.5))
	testing.expect_value(t, no_map.perceptual_roughness, f32(0.8))
	testing.expect_value(t, no_map.base_color.x, f32(0.5))

	coated_factors := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		metallic              = 0,
		perceptual_roughness  = 0.5,
		clearcoat             = 1.4,
		clearcoat_roughness   = -0.2,
	}
	coated := resolve_textured_material(coated_factors, base_linear, mr_linear, true)
	testing.expect_value(t, coated.clearcoat, f32(1))
	testing.expect_value(t, coated.clearcoat_roughness, f32(0))
	coated_plain := resolve_textured_material(coated_factors, base_linear, mr_linear, false)
	testing.expect_value(t, coated_plain.clearcoat, f32(1))
	testing.expect_value(t, coated_plain.clearcoat_roughness, f32(0))

	plain_factors := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		metallic              = 0,
		perceptual_roughness  = 0.5,
	}
	plain_resolved := resolve_textured_material(plain_factors, base_linear, mr_linear, true)
	testing.expect_value(t, plain_resolved.clearcoat, f32(0))
	testing.expect_value(t, plain_resolved.clearcoat_roughness, f32(0))
}

@(test)
test_dielectric_f0_from_ior :: proc(t: ^testing.T) {
	testing.expect_value(t, dielectric_f0(Material{}), f32(0.04))
	testing.expect(t, abs(dielectric_f0(Material{ior = 1.5}) - 0.04) < 1e-6, "ior 1.5 gives 0.04")
	testing.expect(t, abs(dielectric_f0(Material{ior = 2}) - 1.0 / 9.0) < 1e-6, "ior 2 gives 1/9")
	testing.expect_value(t, dielectric_f0(Material{ior = 1}), f32(0))
	testing.expect_value(
		t,
		make_metallic_roughness({1, 1, 1}, 0, 0.5, 0, {1, 1, 1}, 0.25).f0,
		vmath.Vec3{0.25, 0.25, 0.25},
	)
	testing.expect_value(
		t,
		make_metallic_roughness({1, 1, 1}, 1, 0.5, 0, {1, 1, 1}, 0.25).f0,
		vmath.Vec3{1, 1, 1},
	)
}

@(test)
test_sheen_layer :: proc(t: ^testing.T) {
	testing.expect(
		t,
		abs(charlie_distribution(0, 1) - 0.47746483) < 1e-6,
		"charlie D at no_h=0, r=1",
	)
	testing.expect_value(t, charlie_distribution(1, 0.5), f32(0))
	middle := sheen_middle(0.5)
	testing.expect_value(
		t,
		sheen_visibility(0.3, 0.8, 0.5, middle),
		sheen_visibility(0.8, 0.3, 0.5, middle),
	)

	base := vmath.Vec3{0.1, 0.2, 0.3}
	testing.expect_value(t, apply_sheen_layer(base, {0, 0, 0}, 0.5, 0.3, 0.4, 0.6), base)

	n := vmath.Vec3{0, 0, 1}
	view := vmath.normalize(vmath.Vec3{0.5, 0, 1})
	light := vmath.normalize(vmath.Vec3{-0.5, 0, 1})
	plain := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {0.8, 0.8, 0.8},
		perceptual_roughness  = 0.5,
	}
	rough_variant := plain
	rough_variant.sheen_roughness_factor = 0.9
	sheened := plain
	sheened.sheen_color_factor = {1, 1, 1}
	sheened.sheen_roughness_factor = 0.5

	plain_brdf := evaluate_brdf(plain, n, view, light)
	testing.expect_value(t, evaluate_brdf(rough_variant, n, view, light), plain_brdf)
	sheen_brdf := evaluate_brdf(sheened, n, view, light)
	testing.expect(t, sheen_brdf != plain_brdf, "white sheen changes the BRDF")
}

@(test)
test_transmission_resolve :: proc(t: ^testing.T) {
	factors := material_default()
	factors.transmission = 0.5
	factors.attenuation_color = {0.5, 0.25, 2}
	factors.attenuation_distance = 0.25
	resolved := resolve_textured_material(factors, {1, 1, 1}, {}, false)
	testing.expect_value(t, resolved.transmission, f32(0.5))
	testing.expect_value(t, resolved.attenuation_color, vmath.Vec3{0.5, 0.25, 1})
	testing.expect_value(t, resolved.attenuation_distance, f32(0.25))
}

@(test)
test_iridescence_layer :: proc(t: ^testing.T) {
	f := iridescent_fresnel(1, 1.3, {0.04, 0.04, 0.04}, 400, 1)
	testing.expect(t, f.x == f.x && f.y == f.y && f.z == f.z, "iridescent fresnel finite")
	testing.expect(
		t,
		f.x >= 0 && f.x <= 1 && f.y >= 0 && f.y <= 1 && f.z >= 0 && f.z <= 1,
		"iridescent fresnel in range",
	)
	testing.expect(
		t,
		max(f.x, max(f.y, f.z)) - min(f.x, min(f.y, f.z)) > 0.001,
		"iridescent fresnel hue spread at 400nm",
	)
	testing.expect(
		t,
		iridescent_fresnel(1, 1.3, {0.04, 0.04, 0.04}, 200, 1) !=
		iridescent_fresnel(1, 1.3, {0.04, 0.04, 0.04}, 600, 1),
		"thickness changes the interference color",
	)

	plain := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		perceptual_roughness  = 0.25,
	}
	n := vmath.Vec3{0, 0, 1}
	guarded := plain
	guarded.iridescence = 1
	guarded_brdf := evaluate_brdf(guarded, n, n, n)
	plain_brdf := evaluate_brdf(plain, n, n, n)
	testing.expect(
		t,
		guarded_brdf.x == guarded_brdf.x &&
		guarded_brdf.y == guarded_brdf.y &&
		guarded_brdf.z == guarded_brdf.z,
		"default ior/thickness guards stay finite",
	)
	testing.expect(t, guarded_brdf != plain_brdf, "iridescence changes the BRDF")
	testing.expect(
		t,
		guarded_brdf.x >= 0 && guarded_brdf.y >= 0 && guarded_brdf.z >= 0,
		"guarded BRDF non-negative",
	)
}

@(test)
test_anisotropy_layer :: proc(t: ^testing.T) {
	testing.expect(
		t,
		abs(ggx_distribution_anisotropic(1, 0, 0, 0.25, 0.25) - ggx_distribution(1, 0.25)) < 1e-4,
		"anisotropic D reduces to isotropic GGX at at=ab",
	)

	plain := Material {
		specular_factor       = 1,
		specular_color_factor = {1, 1, 1},
		base_color            = {1, 1, 1},
		perceptual_roughness  = 0.25,
	}
	n := vmath.Vec3{0, 0, 1}
	testing.expect_value(
		t,
		evaluate_brdf(plain, n, n, n, {1, 0, 0, 1}),
		evaluate_brdf(plain, n, n, n),
	)

	aniso := plain
	aniso.anisotropy = 1
	iso_brdf := evaluate_brdf(plain, n, n, n, {1, 0, 0, 1})
	aniso_brdf := evaluate_brdf(aniso, n, n, n, {1, 0, 0, 1})
	testing.expect(t, aniso_brdf.z < iso_brdf.z, "anisotropy broadens the specular peak")
	testing.expect(t, aniso_brdf.x != iso_brdf.x, "anisotropy changes the BRDF")
}

@(test)
test_specular_tint_and_f0 :: proc(t: ^testing.T) {
	testing.expect_value(t, specular_tint(material_default()), vmath.Vec3{1, 1, 1})
	// A factor or colour of 0 reflects nothing.
	testing.expect_value(
		t,
		specular_tint(Material{specular_color_factor = {1, 1, 1}}),
		vmath.Vec3{},
	)
	testing.expect_value(
		t,
		specular_tint(Material{specular_factor = 0.5, specular_color_factor = {0.5, 0, 2}}),
		vmath.Vec3{0.25, 0, 1.0},
	)
	testing.expect_value(
		t,
		make_metallic_roughness({1, 1, 1}, 0, 0.5, 0, {0.5, 0.5, 0.5}).f0,
		vmath.Vec3{0.02, 0.02, 0.02},
	)
	testing.expect_value(
		t,
		make_metallic_roughness({1, 1, 1}, 1, 0.5, 0, {0.5, 0.5, 0.5}).f0,
		vmath.Vec3{1, 1, 1},
	)
}

@(test)
test_any_texture_slot_on_the_second_set_needs_its_derivatives :: proc(t: ^testing.T) {
	material := material_default()
	testing.expect(t, !uses_texcoord1(material), "first set only")
	slots := []^int {
		&material.base_texcoord,
		&material.mr_texcoord,
		&material.normal_texcoord,
		&material.occlusion_texcoord,
		&material.emissive_texcoord,
		&material.clearcoat_texcoord,
		&material.coat_rough_texcoord,
		&material.specular_texcoord,
		&material.specular_color_texcoord,
		&material.sheen_color_texcoord,
		&material.sheen_roughness_texcoord,
		&material.anisotropy_texcoord,
		&material.iridescence_texcoord,
		&material.iridescence_thickness_texcoord,
		&material.transmission_texcoord,
	}
	for slot, i in slots {
		slot^ = 1
		testing.expectf(t, uses_texcoord1(material), "slot %d", i)
		slot^ = 0
	}
}

@(test)
test_resolve_keeps_draw_factors_and_defaults_unset_uv_scales :: proc(t: ^testing.T) {
	factors := material_default()
	factors.emissive = {2, 0.5, 0.25}
	factors.unlit = true
	factors.double_sided = true
	factors.alpha = 0.25
	factors.alpha_mode = .Blend
	factors.ior = 1.8
	factors.env_specular_scale = 0.5
	factors.emissive_texcoord = 1
	factors.normal_transform = {
		offset = {0.5, 0.25},
		scale  = {0, 3},
	}
	resolved := resolve_textured_material(factors, {1, 1, 1}, {}, false)
	testing.expect_value(t, resolved.emissive, factors.emissive)
	testing.expect_value(t, resolved.unlit, true)
	testing.expect_value(t, resolved.double_sided, true)
	testing.expect_value(t, resolved.alpha, f32(0.25))
	testing.expect_value(t, resolved.alpha_mode, Alpha_Mode.Blend)
	testing.expect_value(t, resolved.ior, f32(1.8))
	testing.expect_value(t, resolved.env_specular_scale, f32(0.5))
	testing.expect_value(t, resolved.emissive_texcoord, 1)
	// A flattened axis is deliberate; only an all zero scale means unset.
	testing.expect_value(t, resolved.normal_transform, factors.normal_transform)
	testing.expect_value(t, resolved.base_transform.scale, vmath.Vec2{1, 1})
}

@(test)
test_direct_light_scales_with_visibility :: proc(t: ^testing.T) {
	material := material_default()
	n := vmath.Vec3{0, 0, 1}
	light := vmath.normalize(vmath.Vec3{0, 0.6, 0.8})
	full := evaluate_direct(material, n, n, light, {2, 1, 0.5})
	testing.expect(t, full.x > full.y && full.y > full.z && full.z > 0, "tinted by radiance")
	testing.expect_value(t, evaluate_direct(material, n, n, light, {2, 1, 0.5}, 0.5), full * 0.5)
	testing.expect_value(t, evaluate_direct(material, n, n, light, {2, 1, 0.5}, 4), full)
	for visibility in ([]f32{0, -1}) {
		got := evaluate_direct(material, n, n, light, {2, 1, 0.5}, visibility)
		testing.expectf(t, got == vmath.Vec3{}, "visibility %v: %v", visibility, got)
	}
}

// Leaving a denser medium at a grazing angle reflects everything.
@(test)
test_iridescence_total_internal_reflection_is_full :: proc(t: ^testing.T) {
	got := iridescent_fresnel(2, 1.2, {0.04, 0.04, 0.04}, 400, 0.1)
	testing.expect_value(t, got, vmath.Vec3{1, 1, 1})
}

@(test)
test_octahedral_encode_folds_the_lower_hemisphere :: proc(t: ^testing.T) {
	cases := []struct {
		direction: vmath.Vec3,
		uv:        vmath.Vec2,
	} {
		{{0.6, 0.2, -0.2}, {0.9, 0.7}},
		{{-0.6, 0.2, -0.2}, {0.1, 0.7}},
		{{0.2, -0.6, -0.2}, {0.7, 0.1}},
	}
	for c in cases {
		got := octahedral_encode(c.direction)
		testing.expectf(
			t,
			abs(got.x - c.uv.x) < 1e-6 && abs(got.y - c.uv.y) < 1e-6,
			"%v: %v, not %v",
			c.direction,
			got,
			c.uv,
		)
	}
}
