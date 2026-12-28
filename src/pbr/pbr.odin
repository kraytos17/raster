package pbr

import "core:math"
import "core:math/linalg"
import "core:slice"
import "src:vmath"

MINIMUM_ALPHA :: f32(0.045)

Alpha_Mode :: enum {
	Opaque,
	Mask,
	Blend,
}

Uv_Transform :: struct {
	offset:   vmath.Vec2,
	rotation: f32,
	scale:    vmath.Vec2,
}

Material :: struct {
	base_color:                      vmath.Vec3, // linear-light RGB
	metallic:                        f32,
	perceptual_roughness:            f32,
	// Image-based specular weight; 0 keeps sun-only highlights.
	env_specular_scale:              f32,
	clearcoat:                       f32,
	clearcoat_roughness:             f32,
	specular_factor:                 f32,
	specular_texcoord:               int,
	specular_color_factor:           vmath.Vec3,
	specular_color_texcoord:         int,
	specular_transform:              Uv_Transform,
	specular_color_transform:        Uv_Transform,
	// How much of the highlight goes back toward the light, 0 to 1.
	retroreflection:                 f32,
	retroreflection_texcoord:        int,
	retroreflection_transform:       Uv_Transform,
	unlit:                           bool,
	ior:                             f32,
	sheen_color_factor:              vmath.Vec3,
	sheen_color_texcoord:            int,
	sheen_roughness_factor:          f32,
	sheen_roughness_texcoord:        int,
	sheen_color_transform:           Uv_Transform,
	sheen_roughness_transform:       Uv_Transform,
	anisotropy:                      f32,
	anisotropy_rotation:             f32,
	anisotropy_texcoord:             int,
	anisotropy_transform:            Uv_Transform,
	anisotropy_direction:            vmath.Vec2,
	iridescence:                     f32,
	iridescence_ior:                 f32,
	iridescence_thickness_minimum:   f32,
	iridescence_thickness_maximum:   f32,
	iridescence_thickness:           f32,
	iridescence_texcoord:            int,
	iridescence_transform:           Uv_Transform,
	iridescence_thickness_texcoord:  int,
	iridescence_thickness_transform: Uv_Transform,
	transmission:                    f32,
	// Of a volume, along the view ray through it, in scene units; 0 is a thin wall.
	thickness:                       f32,
	thickness_texcoord:              int,
	thickness_transform:             Uv_Transform,
	attenuation_color:               vmath.Vec3,
	attenuation_distance:            f32,
	transmission_texcoord:           int,
	transmission_transform:          Uv_Transform,
	emissive:                        vmath.Vec3,
	occlusion_strength:              f32,
	double_sided:                    bool,
	alpha:                           f32,
	alpha_cutoff:                    f32,
	alpha_mode:                      Alpha_Mode,
	base_texcoord:                   int,
	mr_texcoord:                     int,
	normal_texcoord:                 int,
	occlusion_texcoord:              int,
	emissive_texcoord:               int,
	clearcoat_texcoord:              int,
	coat_rough_texcoord:             int,
	base_transform:                  Uv_Transform,
	mr_transform:                    Uv_Transform,
	normal_transform:                Uv_Transform,
	occlusion_transform:             Uv_Transform,
	emissive_transform:              Uv_Transform,
	clearcoat_transform:             Uv_Transform,
	coat_rough_transform:            Uv_Transform,
}

// Whether any texture slot samples the second coordinate set, which then needs
// its own screen derivatives.
uses_texcoord1 :: proc(material: Material) -> bool {
	coords := [?]int {
		material.base_texcoord,
		material.mr_texcoord,
		material.normal_texcoord,
		material.occlusion_texcoord,
		material.emissive_texcoord,
		material.clearcoat_texcoord,
		material.coat_rough_texcoord,
		material.specular_texcoord,
		material.specular_color_texcoord,
		material.retroreflection_texcoord,
		material.sheen_color_texcoord,
		material.sheen_roughness_texcoord,
		material.anisotropy_texcoord,
		material.iridescence_texcoord,
		material.iridescence_thickness_texcoord,
		material.thickness_texcoord,
		material.transmission_texcoord,
	}
	return slice.contains(coords[:], 1)
}

@(private = "file")
resolve_uv_transform :: proc(t: Uv_Transform) -> Uv_Transform {
	result := t
	if result.scale.x == 0 && result.scale.y == 0 {
		result.scale = {1, 1}
	}
	return result
}

// Default material: white base, metallic 0, roughness 1.
material_default :: proc() -> Material {
	return Material {
		base_color = {1, 1, 1},
		perceptual_roughness = 1,
		specular_factor = 1,
		specular_color_factor = {1, 1, 1},
		sheen_roughness_factor = 1,
		alpha = 1,
		alpha_cutoff = 0.5,
	}
}

Parameters :: struct {
	diffuse_color:   vmath.Vec3,
	f0:              vmath.Vec3,
	alpha:           f32,
	clearcoat_alpha: f32,
}

perceptual_roughness_to_alpha :: proc(perceptual_roughness: f32) -> f32 {
	roughness := vmath.saturate(perceptual_roughness)
	return max(roughness * roughness, MINIMUM_ALPHA)
}

specular_tint :: proc(material: Material) -> vmath.Vec3 {
	factor := material.specular_factor if material.specular_factor != 0 else f32(1)
	cf := material.specular_color_factor
	// A colour above 1 raises the reflectance, which stops at all of the light.
	limit := 1 / dielectric_f0(material)
	return {
		factor * min(cf.x if cf.x != 0 else f32(1), limit),
		factor * min(cf.y if cf.y != 0 else f32(1), limit),
		factor * min(cf.z if cf.z != 0 else f32(1), limit),
	}
}

dielectric_f0 :: proc(material: Material) -> f32 {
	if material.ior == 0 {
		return 0.04
	}

	r := (material.ior - 1) / (material.ior + 1)
	return r * r
}

make_metallic_roughness :: proc(
	base_color: vmath.Vec3,
	metallic: f32,
	perceptual_roughness: f32,
	clearcoat_roughness: f32 = 0,
	specular_tint: vmath.Vec3 = {1, 1, 1},
	dielectric_f0: f32 = 0.04,
) -> Parameters {
	metal := vmath.saturate(metallic)
	dielectric_weight := 1 - metal
	return Parameters {
		diffuse_color = {
			base_color.x * dielectric_weight,
			base_color.y * dielectric_weight,
			base_color.z * dielectric_weight,
		},
		f0 = {
			dielectric_f0 * dielectric_weight * specular_tint.x + base_color.x * metal,
			dielectric_f0 * dielectric_weight * specular_tint.y + base_color.y * metal,
			dielectric_f0 * dielectric_weight * specular_tint.z + base_color.z * metal,
		},
		alpha = perceptual_roughness_to_alpha(perceptual_roughness),
		clearcoat_alpha = perceptual_roughness_to_alpha(clearcoat_roughness),
	}
}

// Isotropic Trowbridge-Reitz / GGX normal distribution.
ggx_distribution :: proc(no_h: f32, alpha: f32) -> f32 {
	nh := vmath.saturate(no_h)
	a := max(alpha, MINIMUM_ALPHA)
	alpha2 := a * a
	denominator_base := nh * nh * (alpha2 - 1) + 1
	denominator := f32(math.PI) * denominator_base * denominator_base
	return alpha2 / denominator
}

// Anisotropic GGX normal distribution (spec at/ab parametrization).
ggx_distribution_anisotropic :: proc(no_h, t_dot_h, b_dot_h, at, ab: f32) -> f32 {
	at_c := max(at, MINIMUM_ALPHA)
	ab_c := max(ab, MINIMUM_ALPHA)
	a2 := at_c * ab_c
	f := vmath.Vec3{ab_c * t_dot_h, at_c * b_dot_h, a2 * no_h}
	denominator := vmath.dot(f, f)
	if denominator <= 0 {
		return 0
	}

	w2 := a2 / denominator
	return a2 * w2 * w2 / f32(math.PI)
}

// Anisotropic GGX visibility, clamped per spec.
ggx_visibility_anisotropic :: proc(
	no_l, no_v, b_dot_v, t_dot_v, t_dot_l, b_dot_l, at, ab: f32,
) -> f32 {
	at_c := max(at, MINIMUM_ALPHA)
	ab_c := max(ab, MINIMUM_ALPHA)
	ggxv := no_l * vmath.length(vmath.Vec3{at_c * t_dot_v, ab_c * b_dot_v, no_v})
	ggxl := no_v * vmath.length(vmath.Vec3{at_c * t_dot_l, ab_c * b_dot_l, no_l})
	denominator := ggxv + ggxl
	return denominator > 0 ? clamp(0.5 / denominator, 0, 1) : 0
}

// Height-correlated Smith-GGX visibility, G / (4 NoV NoL).
smith_ggx_correlated_visibility :: proc(no_v: f32, no_l: f32, alpha: f32) -> f32 {
	nv := vmath.saturate(no_v)
	nl := vmath.saturate(no_l)
	if nv <= 0 || nl <= 0 {
		return 0
	}

	a := max(alpha, MINIMUM_ALPHA)
	alpha2 := a * a
	lambda_v := nl * math.sqrt(nv * nv * (1 - alpha2) + alpha2)
	lambda_l := nv * math.sqrt(nl * nl * (1 - alpha2) + alpha2)
	denominator := lambda_v + lambda_l
	return denominator > 0 ? 0.5 / denominator : 0
}

ior_to_fresnel0 :: proc(transmitted_ior, incident_ior: f32) -> f32 {
	d := (transmitted_ior - incident_ior) / (transmitted_ior + incident_ior)
	return d * d
}

fresnel0_to_ior :: proc(f0: f32) -> f32 {
	s := math.sqrt(max(f0, 0))
	return (1 + s) / (1 - s)
}

eval_sensitivity :: proc(opd: f32, shift: vmath.Vec3) -> vmath.Vec3 {
	phase := 2 * f32(math.PI) * opd * 1.0e-9
	val := vmath.Vec3{5.4856e-13, 4.4201e-13, 5.2481e-13}
	pos := vmath.Vec3{1.6810e6, 1.7953e6, 2.2084e6}
	var := vmath.Vec3{4.3278e9, 9.3046e9, 6.6121e9}
	xyz := vmath.Vec3 {
		val.x *
		math.sqrt(2 * f32(math.PI) * var.x) *
		math.cos(pos.x * phase + shift.x) *
		math.exp(-phase * phase * var.x),
		val.y *
		math.sqrt(2 * f32(math.PI) * var.y) *
		math.cos(pos.y * phase + shift.y) *
		math.exp(-phase * phase * var.y),
		val.z *
		math.sqrt(2 * f32(math.PI) * var.z) *
		math.cos(pos.z * phase + shift.z) *
		math.exp(-phase * phase * var.z),
	}

	xyz.x +=
		9.7470e-14 *
		math.sqrt(2 * f32(math.PI) * 4.5282e9) *
		math.cos(2.2399e6 * phase + shift.x) *
		math.exp(-4.5282e9 * phase * phase)

	xyz /= 1.0685e-7
	return {
		3.2404542 * xyz.x - 0.9692660 * xyz.y + 0.0556434 * xyz.z,
		-1.5371385 * xyz.x + 1.8760108 * xyz.y - 0.2040259 * xyz.z,
		-0.4985314 * xyz.x + 0.0415560 * xyz.y + 1.0572252 * xyz.z,
	}
}

iridescent_fresnel :: proc(
	outside_ior, iridescence_ior: f32,
	base_f0: vmath.Vec3,
	thickness_nm: f32,
	cos_theta1: f32,
) -> vmath.Vec3 {
	cos1 := clamp(cos_theta1, 0, 1)
	r0 := ior_to_fresnel0(iridescence_ior, outside_ior)
	r12 := fresnel_schlick(r0, cos1)
	t121 := 1 - r12
	sin_theta2_sq :=
		(outside_ior / iridescence_ior) * (outside_ior / iridescence_ior) * (1 - cos1 * cos1)

	cos_theta2_sq := 1 - sin_theta2_sq
	if cos_theta2_sq < 0 {
		return {1, 1, 1}
	}

	cos2 := math.sqrt(cos_theta2_sq)
	base_ior := vmath.Vec3 {
		fresnel0_to_ior(clamp(base_f0.x + 0.0001, 0, 0.9999)),
		fresnel0_to_ior(clamp(base_f0.y + 0.0001, 0, 0.9999)),
		fresnel0_to_ior(clamp(base_f0.z + 0.0001, 0, 0.9999)),
	}
	r23 := vmath.Vec3 {
		fresnel_schlick(ior_to_fresnel0(base_ior.x, iridescence_ior), cos2),
		fresnel_schlick(ior_to_fresnel0(base_ior.y, iridescence_ior), cos2),
		fresnel_schlick(ior_to_fresnel0(base_ior.z, iridescence_ior), cos2),
	}

	opd := 2 * iridescence_ior * thickness_nm * cos2
	phi12: f32 = iridescence_ior < outside_ior ? f32(math.PI) : 0
	phi21 := f32(math.PI) - phi12
	phi := vmath.Vec3 {
		phi21 + (base_ior.x < iridescence_ior ? f32(math.PI) : 0),
		phi21 + (base_ior.y < iridescence_ior ? f32(math.PI) : 0),
		phi21 + (base_ior.z < iridescence_ior ? f32(math.PI) : 0),
	}
	r123 := vmath.Vec3 {
		clamp(r12 * r23.x, 1e-5, 0.9999),
		clamp(r12 * r23.y, 1e-5, 0.9999),
		clamp(r12 * r23.z, 1e-5, 0.9999),
	}

	r123_sqrt := vmath.Vec3{math.sqrt(r123.x), math.sqrt(r123.y), math.sqrt(r123.z)}
	rs := vmath.Vec3 {
		t121 * t121 * r23.x / (1 - r123.x),
		t121 * t121 * r23.y / (1 - r123.y),
		t121 * t121 * r23.z / (1 - r123.z),
	}

	result := vmath.Vec3{r12, r12, r12} + rs
	cm := rs - vmath.Vec3{t121, t121, t121}
	for m in 1 ..= 2 {
		cm *= r123_sqrt
		sm := eval_sensitivity(f32(m) * opd, f32(m) * phi)
		result += cm * (sm * 2)
	}
	return {max(result.x, 0), max(result.y, 0), max(result.z, 0)}
}

fresnel_schlick :: proc(f0: f32, vo_h: f32) -> f32 {
	cosine := vmath.saturate(vo_h)
	one_minus_cosine := 1 - cosine
	x2 := one_minus_cosine * one_minus_cosine
	x4 := x2 * x2
	x5 := x4 * one_minus_cosine
	return f0 + (1 - f0) * x5
}

fresnel_schlick_vec :: proc(f0: vmath.Vec3, vo_h: f32) -> vmath.Vec3 {
	return {fresnel_schlick(f0.x, vo_h), fresnel_schlick(f0.y, vo_h), fresnel_schlick(f0.z, vo_h)}
}

// Split-sum GGX preintegrated DFG approximation (Lazarov/Karis fit).
// Returns (A, B) for prefiltered_env * (F0 * A + B).
integrate_brdf_approx :: proc(no_v: f32, perceptual_roughness: f32) -> vmath.Vec2 {
	nv := vmath.saturate(no_v)
	roughness := vmath.saturate(perceptual_roughness)
	r_x := 1 - roughness
	r_y := f32(0.0425) - f32(0.0275) * roughness
	r_z := f32(1.04) - f32(0.572) * roughness
	r_w := f32(-0.04) + f32(0.022) * roughness
	a004 := min(r_x * r_x, linalg.exp2(f32(-9.28) * nv)) * r_x + r_y
	return {
		max(f32(-1.04) * a004 + r_z, 0),
		// Clamped at zero: a negative DFG bias would subtract reflected energy.
		max(f32(1.04) * a004 + r_w, 0),
	}
}

apply_split_sum_specular :: proc(
	prefiltered_environment: vmath.Vec3,
	f0: vmath.Vec3,
	dfg: vmath.Vec2,
	scale: f32 = 1,
) -> vmath.Vec3 {
	return {
		prefiltered_environment.x * (f0.x * dfg.x + dfg.y) * scale,
		prefiltered_environment.y * (f0.y * dfg.x + dfg.y) * scale,
		prefiltered_environment.z * (f0.z * dfg.x + dfg.y) * scale,
	}
}

// Clearcoat split-sum IBL: dielectric F0 = 0.04, weighted by the coat factor.
apply_coat_specular_irradiance :: proc(
	prefiltered_environment: vmath.Vec3,
	dfg: vmath.Vec2,
	clearcoat: f32,
	scale: f32 = 1,
) -> vmath.Vec3 {
	specular := apply_split_sum_specular(prefiltered_environment, {0.04, 0.04, 0.04}, dfg, scale)
	return {specular.x * clearcoat, specular.y * clearcoat, specular.z * clearcoat}
}

// Dielectric clearcoat lobe over the base BRDF; base attenuated by the coat
// transmission (1 - Fcc * clearcoat).
apply_clearcoat_layer :: proc(
	base_brdf: vmath.Vec3,
	no_h: f32,
	no_v: f32,
	no_l: f32,
	vo_h: f32,
	clearcoat_alpha: f32,
	clearcoat: f32,
	gloss: f32 = 1,
) -> vmath.Vec3 {
	coat_fresnel := fresnel_schlick(0.04, vo_h)
	base_attenuation := 1 - coat_fresnel * clearcoat
	coat_distribution := ggx_distribution(no_h, clearcoat_alpha)
	coat_visibility := smith_ggx_correlated_visibility(no_v, no_l, clearcoat_alpha)
	coat_scale := clearcoat * coat_distribution * coat_visibility * coat_fresnel * gloss
	return {
		base_brdf.x * base_attenuation + coat_scale,
		base_brdf.y * base_attenuation + coat_scale,
		base_brdf.z * base_attenuation + coat_scale,
	}
}

charlie_distribution :: proc(no_h, sheen_roughness: f32) -> f32 {
	r := vmath.saturate(sheen_roughness)
	alpha_g := max(r * r, 0.0001)
	inv_r := 1 / alpha_g
	nh := vmath.saturate(no_h)
	sin2h := 1 - nh * nh
	return (2 + inv_r) * math.pow(sin2h, inv_r * 0.5) / (2 * f32(math.PI))
}

sheen_lambda_l :: proc(x, alpha_g: f32) -> f32 {
	one_minus_alpha_sq := (1 - alpha_g) * (1 - alpha_g)
	t := one_minus_alpha_sq
	a := f32(21.5473) + (f32(25.3245) - f32(21.5473)) * t
	b := f32(3.82987) + (f32(3.32435) - f32(3.82987)) * t
	c := f32(0.19823) + (f32(0.16801) - f32(0.19823)) * t
	d := f32(-1.97760) + (f32(-1.27393) - f32(-1.97760)) * t
	e := f32(-4.32054) + (f32(-4.85967) - f32(-4.32054)) * t
	return a / (1 + b * math.pow(x, c)) + d * x + e
}

// `middle` is sheen_lambda_l at 0.5.
@(private = "file")
sheen_lambda :: proc(cos_theta, alpha_g, middle: f32) -> f32 {
	if abs(cos_theta) < 0.5 {
		return math.exp(sheen_lambda_l(cos_theta, alpha_g))
	}
	return math.exp(2 * middle - sheen_lambda_l(1 - cos_theta, alpha_g))
}

@(private = "file")
sheen_alpha :: proc(sheen_roughness: f32) -> f32 {
	r := vmath.saturate(sheen_roughness)
	return max(r * r, 0.0001)
}

// The part of sheen_visibility that depends on the roughness alone.
sheen_middle :: proc(sheen_roughness: f32) -> f32 {
	return sheen_lambda_l(0.5, sheen_alpha(sheen_roughness))
}

sheen_visibility :: proc(no_v, no_l, sheen_roughness, middle: f32) -> f32 {
	alpha_g := sheen_alpha(sheen_roughness)
	nv := vmath.saturate(no_v)
	nl := vmath.saturate(no_l)
	lambda_v := sheen_lambda(nv, alpha_g, middle)
	lambda_l := sheen_lambda(nl, alpha_g, middle)
	denominator := (1 + lambda_v + lambda_l) * 4 * nv * nl
	return denominator > 0 ? 1 / denominator : 0
}

// Cloth E(cos) approximation: existing analytic split-sum DFG at unit F0.
sheen_energy :: proc(cos_theta, sheen_roughness: f32) -> f32 {
	dfg := integrate_brdf_approx(cos_theta, sheen_roughness)
	return clamp(dfg.x + dfg.y, 0, 1)
}

apply_sheen_layer :: proc(
	base_brdf, sheen_color: vmath.Vec3,
	sheen_roughness, no_h, no_v, no_l: f32,
) -> vmath.Vec3 {
	color := vmath.Vec3 {
		vmath.saturate(sheen_color.x),
		vmath.saturate(sheen_color.y),
		vmath.saturate(sheen_color.z),
	}

	max_sheen := max(color.x, max(color.y, color.z))
	scaling := clamp(
		min(
			1 - max_sheen * sheen_energy(no_v, sheen_roughness),
			1 - max_sheen * sheen_energy(no_l, sheen_roughness),
		),
		0,
		1,
	)

	lobe :=
		charlie_distribution(no_h, sheen_roughness) *
		sheen_visibility(no_v, no_l, sheen_roughness, sheen_middle(sheen_roughness))
	return {
		base_brdf.x * scaling + color.x * lobe,
		base_brdf.y * scaling + color.y * lobe,
		base_brdf.z * scaling + color.z * lobe,
	}
}

// The metal and dielectric part of the BRDF for one view direction, which a
// retroreflective surface evaluates twice.
@(private = "file")
base_lobe :: proc(
	material: Material,
	parameters: Parameters,
	normal, view, light, half_vector: vmath.Vec3,
	tangent: vmath.Vec4,
	no_v, no_l, gloss: f32,
) -> vmath.Vec3 {
	no_h := vmath.saturate(vmath.dot(normal, half_vector))
	vo_h := vmath.saturate(vmath.dot(view, half_vector))
	distribution := ggx_distribution(no_h, parameters.alpha)
	visibility := smith_ggx_correlated_visibility(no_v, no_l, parameters.alpha)
	strength := vmath.saturate(material.anisotropy)
	if strength > 0 {
		dir2 := material.anisotropy_direction
		if dir2.x * dir2.x + dir2.y * dir2.y == 0 {
			dir2 = {math.cos(material.anisotropy_rotation), math.sin(material.anisotropy_rotation)}
		}

		tangent_len2 := tangent.x * tangent.x + tangent.y * tangent.y + tangent.z * tangent.z
		if tangent_len2 > 0 {
			axis := vmath.normalize(vmath.Vec3{tangent.x, tangent.y, tangent.z})
			bitangent_raw := vmath.cross(normal, axis) * tangent.w
			if vmath.length_squared(bitangent_raw) > 0 {
				bitangent := vmath.normalize(bitangent_raw)
				t_dir := vmath.normalize(axis * dir2.x + bitangent * dir2.y)
				b_dir_raw := vmath.cross(normal, t_dir)
				if vmath.length_squared(b_dir_raw) > 0 {
					b_dir := vmath.normalize(b_dir_raw)
					at := vmath.lerp(parameters.alpha, 1, strength * strength)
					ab := parameters.alpha
					distribution = ggx_distribution_anisotropic(
						no_h,
						vmath.dot(t_dir, half_vector),
						vmath.dot(b_dir, half_vector),
						at,
						ab,
					)
					visibility = ggx_visibility_anisotropic(
						no_l,
						no_v,
						vmath.dot(b_dir, view),
						vmath.dot(t_dir, view),
						vmath.dot(t_dir, light),
						vmath.dot(b_dir, light),
						at,
						ab,
					)
				}
			}
		}
	}

	fresnel := fresnel_schlick_vec(parameters.f0, vo_h)
	specular_scale := distribution * visibility * gloss
	diffuse_scale := 1 / f32(math.PI)
	irid_strength := vmath.saturate(material.iridescence)
	if irid_strength <= 0 {
		return {
			parameters.diffuse_color.x * (1 - fresnel.x) * diffuse_scale +
			fresnel.x * specular_scale,
			parameters.diffuse_color.y * (1 - fresnel.y) * diffuse_scale +
			fresnel.y * specular_scale,
			parameters.diffuse_color.z * (1 - fresnel.z) * diffuse_scale +
			fresnel.z * specular_scale,
		}
	}

	irid_ior := material.iridescence_ior
	if irid_ior < 1 {
		irid_ior = 1.3
	}

	thickness := material.iridescence_thickness
	if thickness == 0 {
		thickness = material.iridescence_thickness_maximum
		if thickness == 0 {
			thickness = 400
		}
	}

	irid_f := iridescent_fresnel(1, irid_ior, parameters.f0, thickness, vo_h)
	alpha := vmath.Vec3 {
		vmath.lerp(fresnel.x, irid_f.x, irid_strength),
		vmath.lerp(fresnel.y, irid_f.y, irid_strength),
		vmath.lerp(fresnel.z, irid_f.z, irid_strength),
	}

	alpha_max := max(alpha.x, max(alpha.y, alpha.z))
	diffuse_term := vmath.Vec3 {
		parameters.diffuse_color.x * (1 - fresnel.x) * diffuse_scale,
		parameters.diffuse_color.y * (1 - fresnel.y) * diffuse_scale,
		parameters.diffuse_color.z * (1 - fresnel.z) * diffuse_scale,
	}
	return {
		(1 - alpha_max) * diffuse_term.x + alpha.x * specular_scale,
		(1 - alpha_max) * diffuse_term.y + alpha.y * specular_scale,
		(1 - alpha_max) * diffuse_term.z + alpha.z * specular_scale,
	}
}

// Whether two directions have a half vector between them.
@(private = "file")
half_between :: proc(a, b: vmath.Vec3) -> (half_vector: vmath.Vec3, ok: bool) {
	half_sum := a + b
	half_length_squared := vmath.length_squared(half_sum)
	if !(half_length_squared > 0) ||
	   math.is_inf(half_length_squared) ||
	   math.is_nan(half_length_squared) {
		return {}, false
	}
	return vmath.normalize(half_sum), true
}

// Direct Cook-Torrance BRDF. `light` points from the surface toward the
// source. Not multiplied by radiance or NoL; evaluate_direct does that.
evaluate_brdf :: proc(
	material: Material,
	normal, view, light: vmath.Vec3,
	tangent: vmath.Vec4 = {},
	diffuse_weight: f32 = 1, // below 1 where light passes through instead
	gloss: f32 = 1, // scales the highlights
) -> vmath.Vec3 {
	no_l := vmath.saturate(vmath.dot(normal, light))
	no_v := vmath.saturate(vmath.dot(normal, view))
	if no_l <= 0 || no_v <= 0 {
		return {}
	}

	half_vector, has_half := half_between(view, light)
	if !has_half {
		return {}
	}

	no_h := vmath.saturate(vmath.dot(normal, half_vector))
	vo_h := vmath.saturate(vmath.dot(view, half_vector))
	parameters := make_metallic_roughness(
		material.base_color,
		material.metallic,
		material.perceptual_roughness,
		material.clearcoat_roughness,
		specular_tint(material),
		dielectric_f0(material),
	)

	parameters.diffuse_color *= diffuse_weight
	result := base_lobe(
		material,
		parameters,
		normal,
		view,
		light,
		half_vector,
		tangent,
		no_v,
		no_l,
		gloss,
	)

	// Retroreflection is the same lobe seen from the view mirrored about the normal.
	// The layers above it stay as they are.
	retro := vmath.saturate(material.retroreflection)
	if retro > 0 {
		mirrored := normal * (2 * vmath.dot(normal, view)) - view
		back: vmath.Vec3
		if back_half, ok := half_between(mirrored, light); ok {
			back = base_lobe(
				material,
				parameters,
				normal,
				mirrored,
				light,
				back_half,
				tangent,
				no_v,
				no_l,
				gloss,
			)
		}
		result += (back - result) * retro
	}

	coat := vmath.saturate(material.clearcoat)
	if max(
		   material.sheen_color_factor.x,
		   max(material.sheen_color_factor.y, material.sheen_color_factor.z),
	   ) >
	   0 {
		result = apply_sheen_layer(
			result,
			material.sheen_color_factor,
			material.sheen_roughness_factor,
			no_h,
			no_v,
			no_l,
		)
	}
	if coat == 0 {
		return result
	}
	return apply_clearcoat_layer(
		result,
		no_h,
		no_v,
		no_l,
		vo_h,
		parameters.clearcoat_alpha,
		coat,
		gloss,
	)
}

// One directional-light contribution. Shadow visibility scales incident
// radiance only, not the BRDF or albedo.
evaluate_direct :: proc(
	material: Material,
	normal, view, light: vmath.Vec3,
	sun_radiance: vmath.Vec3 = {1, 1, 1},
	visibility: f32 = 1,
	tangent: vmath.Vec4 = {},
	diffuse_weight: f32 = 1,
	gloss: f32 = 1,
) -> vmath.Vec3 {
	no_l := vmath.saturate(vmath.dot(normal, light))
	if no_l <= 0 || vmath.saturate(visibility) <= 0 {
		return {}
	}

	brdf := evaluate_brdf(material, normal, view, light, tangent, diffuse_weight, gloss)
	scale := no_l * vmath.saturate(visibility)
	return {
		brdf.x * sun_radiance.x * scale,
		brdf.y * sun_radiance.y * scale,
		brdf.z * sun_radiance.z * scale,
	}
}

// Octahedral direction encoding to [0, 1]^2 with lower-hemisphere fold.
// sign(0) is +1; a zero vector maps to the center.
octahedral_encode :: proc(direction: vmath.Vec3) -> vmath.Vec2 {
	extent := abs(direction.x) + abs(direction.y) + abs(direction.z)
	scale: f32 = extent > 0 ? 1 / extent : 0
	folded_x := direction.x * scale
	folded_y := direction.y * scale
	folded_z := direction.z * scale
	sign_x: f32 = folded_x < 0 ? -1 : 1
	sign_y: f32 = folded_y < 0 ? -1 : 1
	if folded_z >= 0 {
		return {folded_x * 0.5 + 0.5, folded_y * 0.5 + 0.5}
	}
	return {(1 - abs(folded_y)) * sign_x * 0.5 + 0.5, (1 - abs(folded_x)) * sign_y * 0.5 + 0.5}
}

// Prefiltered GGX mip by perceptual roughness: level 0 is the mirror
// environment, the last level the broadest convolution.
env_specular_lod :: proc(perceptual_roughness: f32, levels: int) -> f32 {
	if levels == 0 {
		return 0
	}

	max_lod := f32(levels - 1)
	return vmath.saturate(perceptual_roughness) * max_lod
}

// The factors that base colour and metallic-roughness samples modulate.
// mr_linear: G = roughness, B = metallic (R/A ignored).
textured_surface :: proc(
	factors: Material,
	base_linear: vmath.Vec3,
	mr_linear: vmath.Vec3,
	has_mr_texture: bool,
) -> (
	base_color: vmath.Vec3,
	metallic, roughness: f32,
) {
	base_color = {
		vmath.saturate(factors.base_color.x * base_linear.x),
		vmath.saturate(factors.base_color.y * base_linear.y),
		vmath.saturate(factors.base_color.z * base_linear.z),
	}

	metallic = vmath.saturate(factors.metallic * (has_mr_texture ? mr_linear.z : 1))
	roughness = vmath.saturate(factors.perceptual_roughness * (has_mr_texture ? mr_linear.y : 1))
	return
}

// Combine per-draw factors with texture samples. Clearcoat stays factors-only.
resolve_textured_material :: proc(
	factors: Material,
	base_linear: vmath.Vec3,
	mr_linear: vmath.Vec3,
	has_mr_texture: bool,
) -> Material {
	base_color, metallic, roughness := textured_surface(
		factors,
		base_linear,
		mr_linear,
		has_mr_texture,
	)
	return Material {
		base_color = base_color,
		metallic = metallic,
		perceptual_roughness = roughness,
		env_specular_scale = factors.env_specular_scale,
		clearcoat = vmath.saturate(factors.clearcoat),
		clearcoat_roughness = vmath.saturate(factors.clearcoat_roughness),
		specular_factor = vmath.saturate(factors.specular_factor),
		specular_texcoord = factors.specular_texcoord,
		specular_color_factor = {
			max(factors.specular_color_factor.x, 0),
			max(factors.specular_color_factor.y, 0),
			max(factors.specular_color_factor.z, 0),
		},
		specular_color_texcoord = factors.specular_color_texcoord,
		retroreflection = vmath.saturate(factors.retroreflection),
		retroreflection_texcoord = factors.retroreflection_texcoord,
		retroreflection_transform = resolve_uv_transform(factors.retroreflection_transform),
		emissive = factors.emissive,
		occlusion_strength = vmath.saturate(factors.occlusion_strength),
		double_sided = factors.double_sided,
		unlit = factors.unlit,
		ior = factors.ior,
		alpha = factors.alpha,
		alpha_cutoff = vmath.saturate(factors.alpha_cutoff),
		alpha_mode = factors.alpha_mode,
		base_texcoord = factors.base_texcoord,
		mr_texcoord = factors.mr_texcoord,
		normal_texcoord = factors.normal_texcoord,
		occlusion_texcoord = factors.occlusion_texcoord,
		emissive_texcoord = factors.emissive_texcoord,
		clearcoat_texcoord = factors.clearcoat_texcoord,
		coat_rough_texcoord = factors.coat_rough_texcoord,
		base_transform = resolve_uv_transform(factors.base_transform),
		mr_transform = resolve_uv_transform(factors.mr_transform),
		normal_transform = resolve_uv_transform(factors.normal_transform),
		occlusion_transform = resolve_uv_transform(factors.occlusion_transform),
		emissive_transform = resolve_uv_transform(factors.emissive_transform),
		clearcoat_transform = resolve_uv_transform(factors.clearcoat_transform),
		coat_rough_transform = resolve_uv_transform(factors.coat_rough_transform),
		specular_transform = resolve_uv_transform(factors.specular_transform),
		specular_color_transform = resolve_uv_transform(factors.specular_color_transform),
		sheen_color_factor = {
			vmath.saturate(factors.sheen_color_factor.x),
			vmath.saturate(factors.sheen_color_factor.y),
			vmath.saturate(factors.sheen_color_factor.z),
		},
		sheen_color_texcoord = factors.sheen_color_texcoord,
		sheen_roughness_factor = vmath.saturate(factors.sheen_roughness_factor),
		sheen_roughness_texcoord = factors.sheen_roughness_texcoord,
		sheen_color_transform = resolve_uv_transform(factors.sheen_color_transform),
		sheen_roughness_transform = resolve_uv_transform(factors.sheen_roughness_transform),
		anisotropy = vmath.saturate(factors.anisotropy),
		anisotropy_rotation = factors.anisotropy_rotation,
		anisotropy_texcoord = factors.anisotropy_texcoord,
		anisotropy_transform = resolve_uv_transform(factors.anisotropy_transform),
		iridescence = vmath.saturate(factors.iridescence),
		iridescence_ior = factors.iridescence_ior,
		iridescence_thickness_minimum = factors.iridescence_thickness_minimum,
		iridescence_thickness_maximum = factors.iridescence_thickness_maximum,
		iridescence_texcoord = factors.iridescence_texcoord,
		iridescence_transform = resolve_uv_transform(factors.iridescence_transform),
		iridescence_thickness_texcoord = factors.iridescence_thickness_texcoord,
		iridescence_thickness_transform = resolve_uv_transform(
			factors.iridescence_thickness_transform,
		),
		transmission = vmath.saturate(factors.transmission),
		thickness = max(factors.thickness, 0),
		thickness_texcoord = factors.thickness_texcoord,
		thickness_transform = resolve_uv_transform(factors.thickness_transform),
		attenuation_color = {
			vmath.saturate(factors.attenuation_color.x),
			vmath.saturate(factors.attenuation_color.y),
			vmath.saturate(factors.attenuation_color.z),
		},
		attenuation_distance = factors.attenuation_distance,
		transmission_texcoord = factors.transmission_texcoord,
		transmission_transform = resolve_uv_transform(factors.transmission_transform),
	}
}
