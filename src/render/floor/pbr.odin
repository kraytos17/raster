package floor

import "core:math"
import simd "core:simd"
import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:raster"
import "src:vmath"
import "src:wide"

// PBR interpolation: uv, normal, position, light clip, and tangent at
// perspective weights a0..a2.
Pbr_Sample :: struct {
	uv:       vmath.Vec2,
	normal:   vmath.Vec3,
	position: vmath.Vec3,
	light:    vmath.Vec4,
	tangent:  vmath.Vec4,
	color:    vmath.Vec4,
	uv1:      vmath.Vec2,
}


interpolate_pbr_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Pbr_Sample {
	common := interpolate_quad(a, b, c, lanes)
	out: [4]Pbr_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			common[lane].uv,
			common[lane].normal,
			common[lane].position,
			common[lane].light,
			common[lane].tangent,
			common[lane].color,
			common[lane].uv1,
		}
	}
	return out
}

// Single-sample shadow test with an inner normalize, matching
// FloorShader::shadow_lit. Used by the PBR quad path; the diffuse path
// shares one normalize via shadow_lit_dot instead.
shadow_lit :: proc(shader: ^Shader, light_clip: vmath.Vec4, normal: vmath.Vec3) -> bool {
	if shader.shadow_map == nil || light_clip.w <= 0 {
		return true
	}

	inv_w := 1 / light_clip.w
	ndc_x := light_clip.x * inv_w
	ndc_y := light_clip.y * inv_w
	ndc_z := light_clip.z * inv_w
	if !is_finite_f32(ndc_x) || !is_finite_f32(ndc_y) || !is_finite_f32(ndc_z) {
		return true
	}
	if ndc_x < -1 || ndc_x > 1 || ndc_y < -1 || ndc_y > 1 || ndc_z < 0 || ndc_z > 1 {
		return true
	}

	sample := raster.viewport_to_screen(ndc_x, ndc_y, SHADOW_MAP_SIZE, SHADOW_MAP_SIZE)
	size := f32(SHADOW_MAP_SIZE)
	if sample.x < 0 || sample.y < 0 || sample.x >= size || sample.y >= size {
		return true
	}

	ix := int(sample.x)
	iy := int(sample.y)
	texel := shader.shadow_map.depth[iy * SHADOW_MAP_SIZE + ix]
	dot := vmath.dot(vmath.normalize(normal), shader.sun_direction)
	slope := 1 - max(dot, 0)
	bias := shader.shadow_bias + shader.shadow_slope * slope
	return ndc_z + bias >= texel
}


// Ambient plus one sun-lit Cook-Torrance lobe with split-sum IBL. The
// irradiance fill replaces the flat ambient when an environment is bound;
// with none bound the caller passes a uniform-ambient irradiance and zero
// specular/coat, which keeps the legacy computation bit-identical.
punctual_attenuation :: proc(distance, range: f32) -> f32 {
	if distance <= 0 {
		return 0
	}

	inv_d2 := 1 / (distance * distance)
	if range <= 0 {
		return inv_d2
	}

	x := distance / range
	cutoff := clamp(1 - x * x * x * x, 0, 1)
	return cutoff * cutoff * inv_d2
}

spot_cone_falloff :: proc(cos_view, inner_cosine, outer_cosine: f32) -> f32 {
	if inner_cosine == outer_cosine {
		return cos_view >= inner_cosine ? 1 : 0
	}

	t := clamp((cos_view - outer_cosine) / (inner_cosine - outer_cosine), 0, 1)
	return t * t * (3 - 2 * t)
}

shade_pbr :: proc(
	shader: ^Shader,
	resolved: pbr.Material,
	position, normal: vmath.Vec3,
	tangent: vmath.Vec4,
	lit: bool,
	irradiance, env_specular: vmath.Vec3,
	dfg: vmath.Vec2,
	coat_light: vmath.Vec3,
	ambient_occlusion: f32,
) -> vmath.Vec3 {
	if resolved.unlit {
		return resolved.base_color
	}

	n := vmath.normalize(normal)
	view := vmath.normalize(shader.eye_position - position)
	sun_radiance := shader.sun_radiance
	visibility := f32(1) if lit else f32(0)
	direct := pbr.evaluate_direct(
		resolved,
		n,
		view,
		shader.sun_direction,
		sun_radiance,
		visibility,
		tangent,
	)
	for li in 0 ..< shader.punctual_count {
		pl := shader.punctual[li]
		switch pl.kind {
		case .Directional:
			direct += pbr.evaluate_direct(
				resolved,
				n,
				view,
				-pl.direction,
				pl.radiance,
				1,
				tangent,
			)
		case .Point:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				att := punctual_attenuation(dist, pl.range)
				direct += pbr.evaluate_direct(
					resolved,
					n,
					view,
					to_light / dist,
					pl.radiance * att,
					1,
					tangent,
				)
			}
		case .Spot:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				l_dir := to_light / dist
				cone := spot_cone_falloff(
					vmath.dot(-l_dir, pl.direction),
					pl.inner_cosine,
					pl.outer_cosine,
				)
				if cone > 0 {
					att := punctual_attenuation(dist, pl.range) * cone
					direct += pbr.evaluate_direct(
						resolved,
						n,
						view,
						l_dir,
						pl.radiance * att,
						1,
						tangent,
					)
				}
			}
		}
	}

	dielectric := 1 - vmath.saturate(resolved.metallic)
	diffuse := vmath.Vec3 {
		resolved.base_color.x * (irradiance.x * dielectric) * ambient_occlusion,
		resolved.base_color.y * (irradiance.y * dielectric) * ambient_occlusion,
		resolved.base_color.z * (irradiance.z * dielectric) * ambient_occlusion,
	}

	sheen_scaling := f32(1)
	sheen_color := resolved.sheen_color_factor
	sheen_max := max(sheen_color.x, max(sheen_color.y, sheen_color.z))
	if sheen_max > 0 {
		sheen_e := pbr.sheen_energy(
			vmath.saturate(vmath.dot(n, view)),
			resolved.sheen_roughness_factor,
		)

		sheen_scaling = clamp(1 - sheen_max * sheen_e, 0, 1)
		diffuse = {
			(resolved.base_color.x * dielectric * sheen_scaling + sheen_color.x * sheen_e) *
			irradiance.x *
			ambient_occlusion,
			(resolved.base_color.y * dielectric * sheen_scaling + sheen_color.y * sheen_e) *
			irradiance.y *
			ambient_occlusion,
			(resolved.base_color.z * dielectric * sheen_scaling + sheen_color.z * sheen_e) *
			irradiance.z *
			ambient_occlusion,
		}
	}

	parameters := pbr.make_metallic_roughness(
		resolved.base_color,
		resolved.metallic,
		resolved.perceptual_roughness,
		0,
		pbr.specular_tint(resolved),
		pbr.dielectric_f0(resolved),
	)
	specular := pbr.apply_split_sum_specular(
		env_specular,
		parameters.f0,
		dfg,
		resolved.env_specular_scale * sheen_scaling,
	)

	specular.x *= ambient_occlusion
	specular.y *= ambient_occlusion
	specular.z *= ambient_occlusion
	transmission_amount := vmath.saturate(resolved.transmission)
	transmitted_contrib: vmath.Vec3 = {}
	if transmission_amount > 0 && shader.transmission_texture != nil {
		ior := resolved.ior
		if ior < 1 {
			ior = 1.5
		}

		eta := 1 / ior
		cos_theta := vmath.saturate(vmath.dot(n, view))
		k := 1 - eta * eta * (1 - cos_theta * cos_theta)
		incident := -view
		refr := incident - n * (2 * vmath.dot(n, incident))
		if k >= 0 {
			refr = eta * incident + n * (eta * cos_theta - math.sqrt(k))
		}

		view_dist := vmath.length(shader.eye_position - position)
		probe_dist := view_dist * 0.02
		if probe_dist > 0 {
			probe := position + refr * probe_dist
			clip := vmath.mul_mat_vec(shader.model_view_projection, {probe.x, probe.y, probe.z, 1})
			if clip.w > 0 {
				suv := vmath.Vec2{clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5}
				tt := shader.transmission_texture
				rough := vmath.saturate(resolved.perceptual_roughness)
				lod_t := rough * rough * f32(len(tt.levels) - 1)
				sampled := texture.sample_trilinear_linear(tt, suv.x, suv.y, lod_t)
				att := vmath.Vec3{1, 1, 1}
				if resolved.attenuation_distance > 0 {
					att_c := resolved.attenuation_color
					if att_c.x == 0 && att_c.y == 0 && att_c.z == 0 {
						att_c = {1, 1, 1}
					}

					ratio := probe_dist / resolved.attenuation_distance
					att = {
						math.pow(clamp(att_c.x, 0, 1), ratio),
						math.pow(clamp(att_c.y, 0, 1), ratio),
						math.pow(clamp(att_c.z, 0, 1), ratio),
					}
				}
				transmitted_contrib = {
					sampled.x * att.x * resolved.base_color.x * transmission_amount,
					sampled.y * att.y * resolved.base_color.y * transmission_amount,
					sampled.z * att.z * resolved.base_color.z * transmission_amount,
				}
				diffuse *= (1 - transmission_amount)
			}
		}
	}
	return vmath.Vec3 {
		direct.x +
		diffuse.x +
		specular.x +
		coat_light.x +
		resolved.emissive.x +
		transmitted_contrib.x,
		direct.y +
		diffuse.y +
		specular.y +
		coat_light.y +
		resolved.emissive.y +
		transmitted_contrib.y,
		direct.z +
		diffuse.z +
		specular.z +
		coat_light.z +
		resolved.emissive.z +
		transmitted_contrib.z,
	}
}

@(private)
sample_slot_rgb :: proc(
	tex: ^texture.Texture2D,
	u, v, u1, v1: [4]f32,
	use_uv1: bool,
	transform: pbr.Uv_Transform,
	derivatives: texture.Quad_Derivatives,
	fallback: [4]vmath.Vec3,
) -> [4]vmath.Vec3 {
	if tex == nil {
		return fallback
	}

	su, sv := u, v
	if use_uv1 {
		su, sv = u1, v1
	}

	apply_uv_transform(&su, &sv, transform)
	return texture.sample_trilinear_rgb_quad4(tex, su, sv, derivatives)
}

@(private)
sample_slot_packed :: proc(
	tex: ^texture.Texture2D,
	u, v, u1, v1: [4]f32,
	use_uv1: bool,
	transform: pbr.Uv_Transform,
	derivatives: texture.Quad_Derivatives,
	fallback: [4]u32,
) -> [4]u32 {
	if tex == nil {
		return fallback
	}

	su, sv := u, v
	if use_uv1 {
		su, sv = u1, v1
	}

	apply_uv_transform(&su, &sv, transform)
	return texture.sample_trilinear_quad4(tex, su, sv, derivatives)
}

@(private)
quad_perturb_normals :: proc(
	samples: ^[4]Pbr_Sample,
	sampled_normal: [4]vmath.Vec3,
	use_normal_map: bool,
) -> [4]vmath.Vec3 {
	surf_normals: [4]vmath.Vec3
	if use_normal_map {
		// Transpose to SoA, perturb all four lanes identically, transpose
		// back. Invisible lanes compute defined values that are never read.
		pnx, pny, pnz, ptx, pty, ptz, ptw, pmx, pmy, pmz: [4]f32
		for lane in 0 ..< 4 {
			normal := samples[lane].normal
			tangent := samples[lane].tangent
			decoded := sampled_normal[lane]
			pnx[lane], pny[lane], pnz[lane] = normal.x, normal.y, normal.z
			ptx[lane], pty[lane], ptz[lane], ptw[lane] = tangent.x, tangent.y, tangent.z, tangent.w
			pmx[lane] = decoded.x * 2 - 1
			pmy[lane] = decoded.y * 2 - 1
			pmz[lane] = decoded.z * 2 - 1
		}

		pox, poy, poz := wide.perturb_normals4(
			simd.from_array(pnx),
			simd.from_array(pny),
			simd.from_array(pnz),
			simd.from_array(ptx),
			simd.from_array(pty),
			simd.from_array(ptz),
			simd.from_array(ptw),
			simd.from_array(pmx),
			simd.from_array(pmy),
			simd.from_array(pmz),
		)

		ox := simd.to_array(pox)
		oy := simd.to_array(poy)
		oz := simd.to_array(poz)
		for lane in 0 ..< 4 {
			surf_normals[lane] = {ox[lane], oy[lane], oz[lane]}
		}
	} else {
		for lane in 0 ..< 4 {
			surf_normals[lane] = samples[lane].normal
		}
	}
	return surf_normals
}

@(private)
Pbr_Resolve_Ctx :: struct {
	shader:                ^Shader,
	quad:                  ^raster.Quad_Barycentrics,
	samples:               ^[4]Pbr_Sample,
	surf_normals:          [4]vmath.Vec3,
	sampled_base:          [4]vmath.Vec3,
	sampled_mr:            [4]vmath.Vec3,
	sampled_emissive:      [4]vmath.Vec3,
	sampled_alpha:         [4]f32,
	sampled_coat:          [4]vmath.Vec3,
	sampled_coat_rough:    [4]vmath.Vec3,
	sampled_specular:      [4]vmath.Vec3,
	sampled_spec_color:    [4]vmath.Vec3,
	sampled_sheen_color:   [4]vmath.Vec3,
	sampled_sheen_rough_a: [4]f32,
	sampled_irid:          [4]vmath.Vec3,
	sampled_transmission:  [4]vmath.Vec3,
	sampled_irid_thick:    [4]vmath.Vec3,
	sampled_aniso:         [4]vmath.Vec3,
}

@(private)
resolve_quad_materials :: proc(
	ctx: ^Pbr_Resolve_Ctx,
) -> (
	resolved_quads: [4]pbr.Material,
	lit_quads: [4]bool,
) {
	shader := ctx.shader
	aniso_cos := math.cos(shader.material.anisotropy_rotation)
	aniso_sin := math.sin(shader.material.anisotropy_rotation)
	for lane in 0 ..< 4 {
		if ctx.quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		resolved_quads[lane] = pbr.resolve_textured_material(
			shader.material,
			ctx.sampled_base[lane],
			ctx.sampled_mr[lane],
			shader.metallic_roughness_texture != nil,
		)
		resolved_quads[lane].base_color = {
			resolved_quads[lane].base_color.x * ctx.samples[lane].color.x,
			resolved_quads[lane].base_color.y * ctx.samples[lane].color.y,
			resolved_quads[lane].base_color.z * ctx.samples[lane].color.z,
		}
		resolved_quads[lane].emissive = {
			resolved_quads[lane].emissive.x * ctx.sampled_emissive[lane].x,
			resolved_quads[lane].emissive.y * ctx.sampled_emissive[lane].y,
			resolved_quads[lane].emissive.z * ctx.sampled_emissive[lane].z,
		}

		resolved_quads[lane].alpha *= ctx.sampled_alpha[lane]
		resolved_quads[lane].clearcoat = vmath.saturate(
			resolved_quads[lane].clearcoat * ctx.sampled_coat[lane].z,
		)
		resolved_quads[lane].clearcoat_roughness = vmath.saturate(
			resolved_quads[lane].clearcoat_roughness * ctx.sampled_coat_rough[lane].y,
		)
		resolved_quads[lane].specular_factor = vmath.saturate(
			resolved_quads[lane].specular_factor * ctx.sampled_specular[lane].z,
		)

		spec_cf := resolved_quads[lane].specular_color_factor
		resolved_quads[lane].specular_color_factor = {
			spec_cf.x * ctx.sampled_spec_color[lane].x,
			spec_cf.y * ctx.sampled_spec_color[lane].y,
			spec_cf.z * ctx.sampled_spec_color[lane].z,
		}

		sheen_cf := resolved_quads[lane].sheen_color_factor
		resolved_quads[lane].sheen_color_factor = {
			sheen_cf.x * ctx.sampled_sheen_color[lane].x,
			sheen_cf.y * ctx.sampled_sheen_color[lane].y,
			sheen_cf.z * ctx.sampled_sheen_color[lane].z,
		}

		resolved_quads[lane].sheen_roughness_factor = vmath.saturate(
			resolved_quads[lane].sheen_roughness_factor * ctx.sampled_sheen_rough_a[lane],
		)
		if shader.iridescence_texture != nil {
			resolved_quads[lane].iridescence = vmath.saturate(
				resolved_quads[lane].iridescence * ctx.sampled_irid[lane].x,
			)
		}
		if shader.transmission_factor_texture != nil {
			resolved_quads[lane].transmission = vmath.saturate(
				resolved_quads[lane].transmission * ctx.sampled_transmission[lane].x,
			)
		}
		if shader.iridescence_thickness_texture != nil {
			resolved_quads[lane].iridescence_thickness = vmath.lerp(
				resolved_quads[lane].iridescence_thickness_minimum,
				resolved_quads[lane].iridescence_thickness_maximum,
				ctx.sampled_irid_thick[lane].y,
			)
		}
		if shader.anisotropy_texture != nil {
			resolved_quads[lane].anisotropy = vmath.saturate(
				resolved_quads[lane].anisotropy * ctx.sampled_aniso[lane].z,
			)

			aniso_dir2 := vmath.Vec2 {
				ctx.sampled_aniso[lane].x * 2 - 1,
				ctx.sampled_aniso[lane].y * 2 - 1,
			}

			aniso_len2 := aniso_dir2.x * aniso_dir2.x + aniso_dir2.y * aniso_dir2.y
			if aniso_len2 > 0 {
				aniso_inv_len := 1 / math.sqrt(aniso_len2)
				aniso_dir2 = {aniso_dir2.x * aniso_inv_len, aniso_dir2.y * aniso_inv_len}
				resolved_quads[lane].anisotropy_direction = {
					aniso_cos * aniso_dir2.x - aniso_sin * aniso_dir2.y,
					aniso_sin * aniso_dir2.x + aniso_cos * aniso_dir2.y,
				}
			}
		}
		lit_quads[lane] = shadow_lit(shader, ctx.samples[lane].light, ctx.surf_normals[lane])
	}
	return resolved_quads, lit_quads
}

@(private)
shade_and_store_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
	surf_normals: [4]vmath.Vec3,
	resolved_quads: [4]pbr.Material,
	lit_quads: [4]bool,
	sampled_occlusion: [4]vmath.Vec3,
) {
	ambient_irradiance := vmath.Vec3{shader.ambient, shader.ambient, shader.ambient}
	irradiance: [4]vmath.Vec3
	env_specular: [4]vmath.Vec3
	dfg: [4]vmath.Vec2
	coat_light: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		irradiance[lane] = ambient_irradiance
	}
	if shader.environment != nil {
		ibl := shader.environment
		shading_normal: [4]vmath.Vec3
		view_direction: [4]vmath.Vec3
		view_dot: [4]f32
		rough: [4]f32
		// SoA copies for the vector block below; invisible lanes hold zeros.
		snx, sny, snz, vdx, vdy, vdz: [4]f32
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 {
				continue
			}

			sn := vmath.normalize(surf_normals[lane])
			vd := vmath.normalize(shader.eye_position - samples[lane].position)
			shading_normal[lane] = sn
			view_direction[lane] = vd
			view_dot[lane] = vmath.dot(sn, vd)
			rough[lane] = resolved_quads[lane].perceptual_roughness
			snx[lane], sny[lane], snz[lane] = sn.x, sn.y, sn.z
			vdx[lane], vdy[lane], vdz[lane] = vd.x, vd.y, vd.z
		}

		dfg_x, dfg_y := wide.brdf_dfg4(simd.from_array(view_dot), simd.from_array(rough))
		rnx, rny, rnz := wide.reflection4(
			simd.from_array(snx),
			simd.from_array(sny),
			simd.from_array(snz),
			simd.from_array(vdx),
			simd.from_array(vdy),
			simd.from_array(vdz),
			simd.from_array(view_dot),
		)
		eu, ev := wide.octahedral_encode4(
			simd.from_array(snx),
			simd.from_array(sny),
			simd.from_array(snz),
		)

		su, sv := wide.octahedral_encode4(rnx, rny, rnz)
		ax := simd.to_array(dfg_x)
		ay := simd.to_array(dfg_y)
		eu_arr := simd.to_array(eu)
		ev_arr := simd.to_array(ev)
		su_arr := simd.to_array(su)
		sv_arr := simd.to_array(sv)
		env_u, env_v: [4]f32
		spec_u1, spec_v1: [4]f32
		for lane in 0 ..< 4 {
			dfg[lane] = {ax[lane], ay[lane]}
			env_u[lane] = eu_arr[lane]
			env_v[lane] = ev_arr[lane]
			spec_u1[lane] = su_arr[lane]
			spec_v1[lane] = sv_arr[lane]
		}

		sampled_irradiance := texture.sample_trilinear_rgb_quad4_lod(
			&ibl.irradiance,
			env_u,
			env_v,
			0,
		)

		do_specular := shader.material.env_specular_scale != 0
		spec_lods: [4]f32
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 {
				continue
			}

			irradiance[lane] = sampled_irradiance[lane]
			if do_specular {
				spec_lods[lane] = pbr.env_specular_lod(
					resolved_quads[lane].perceptual_roughness,
					len(ibl.specular.levels),
				)
			}
		}
		if do_specular {
			env_specular = texture.sample_trilinear_rgb_quad4_per_lane_lod(
				&ibl.specular,
				spec_u1,
				spec_v1,
				spec_lods,
			)
		}

		coat_factor := vmath.saturate(shader.material.clearcoat)
		if coat_factor != 0 && do_specular {
			if shader.clearcoat_texture != nil || shader.clearcoat_roughness_texture != nil {
				coat_factors: [4]f32
				coat_roughs: [4]f32
				coat_lods: [4]f32
				for lane in 0 ..< 4 {
					coat_factors[lane] = resolved_quads[lane].clearcoat
					coat_roughs[lane] = resolved_quads[lane].clearcoat_roughness
					coat_lods[lane] = pbr.env_specular_lod(
						coat_roughs[lane],
						len(ibl.specular.levels),
					)
				}

				sampled_coat_env := texture.sample_trilinear_rgb_quad4_per_lane_lod(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lods,
				)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg4(
					simd.from_array(view_dot),
					simd.from_array(coat_roughs),
				)

				coat_xx := simd.to_array(coat_dfg_x)
				coat_xy := simd.to_array(coat_dfg_y)
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) == 0 {
						continue
					}
					coat_light[lane] = pbr.apply_coat_specular_irradiance(
						sampled_coat_env[lane],
						{coat_xx[lane], coat_xy[lane]},
						coat_factors[lane],
						shader.material.env_specular_scale,
					)
				}
			} else {
				coat_roughness := vmath.saturate(shader.material.clearcoat_roughness)
				coat_lod := pbr.env_specular_lod(coat_roughness, len(ibl.specular.levels))
				sampled_coat1 := texture.sample_trilinear_rgb_quad4_lod(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lod,
				)

				coat_vdot := simd.from_array(view_dot)
				coat_rough := simd.f32x4(coat_roughness)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg4(coat_vdot, coat_rough)
				coat_xx := simd.to_array(coat_dfg_x)
				coat_xy := simd.to_array(coat_dfg_y)
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) == 0 {
						continue
					}
					coat_light[lane] = pbr.apply_coat_specular_irradiance(
						sampled_coat1[lane],
						{coat_xx[lane], coat_xy[lane]},
						coat_factor,
						shader.material.env_specular_scale,
					)
				}
			}
		}
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}
		if resolved_quads[lane].alpha_mode == .Mask &&
		   resolved_quads[lane].alpha < resolved_quads[lane].alpha_cutoff {
			continue
		}

		shaded := shade_pbr(
			shader,
			resolved_quads[lane],
			samples[lane].position,
			surf_normals[lane],
			samples[lane].tangent,
			lit_quads[lane],
			irradiance[lane],
			env_specular[lane],
			dfg[lane],
			coat_light[lane],
			vmath.saturate(
				1 + (sampled_occlusion[lane].x - 1) * resolved_quads[lane].occlusion_strength,
			),
		)
		if hdr != nil {
			index := ((quad_y + (lane >> 1)) * width + quad_x + (lane & 1)) * 3
			if resolved_quads[lane].alpha_mode == .Blend {
				a := resolved_quads[lane].alpha
				hdr[index] = shaded.x * a + hdr[index] * (1 - a)
				hdr[index + 1] = shaded.y * a + hdr[index + 1] * (1 - a)
				hdr[index + 2] = shaded.z * a + hdr[index + 2] * (1 - a)
			} else {
				hdr[index] = shaded.x
				hdr[index + 1] = shaded.y
				hdr[index + 2] = shaded.z
			}
			continue
		}

		pixel_index := (quad_y + (lane >> 1)) * width + quad_x + (lane & 1)
		sr := texture.linear_to_srgb(shaded.x) * 255
		sg := texture.linear_to_srgb(shaded.y) * 255
		sb := texture.linear_to_srgb(shaded.z) * 255
		if resolved_quads[lane].alpha_mode == .Blend {
			a := resolved_quads[lane].alpha
			dst := color[pixel_index]
			dr := f32((dst >> 16) & 0xFF)
			dg := f32((dst >> 8) & 0xFF)
			db := f32(dst & 0xFF)
			color[pixel_index] = texture.pack_channels(
				{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
			)
		} else {
			color[pixel_index] = texture.pack_channels({sb, sg, sr, 255})
		}
	}
}

// Textured PBR store for one 2x2 quad. Lanes run the same scalar
// arithmetic in the same order as the wide SIMD path in
// detail::store_shaded_quad, so output is bit-identical: base/MR/normal
// RGB gathers, tangent-space perturb, per-lane resolve and shadow test,
// then IBL (irradiance, per-lane-LOD specular, coat lobe) and shade.
store_pbr_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
	derivatives: texture.Quad_Derivatives,
) {
	u: [4]f32
	v: [4]f32
	u1: [4]f32
	v1: [4]f32
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv.x
		v[lane] = samples[lane].uv.y
		u1[lane] = samples[lane].uv1.x
		v1[lane] = samples[lane].uv1.y
	}

	sampled_base := sample_slot_rgb(
		shader.texture,
		u,
		v,
		u1,
		v1,
		shader.material.base_texcoord == 1,
		shader.material.base_transform,
		derivatives,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_mr := sample_slot_rgb(
		shader.metallic_roughness_texture,
		u,
		v,
		u1,
		v1,
		shader.material.mr_texcoord == 1,
		shader.material.mr_transform,
		derivatives,
		{},
	)

	use_normal_map := shader.normal_map != nil
	sampled_normal := sample_slot_rgb(
		shader.normal_map,
		u,
		v,
		u1,
		v1,
		shader.material.normal_texcoord == 1,
		shader.material.normal_transform,
		derivatives,
		{},
	)
	sampled_emissive := sample_slot_rgb(
		shader.emissive_texture,
		u,
		v,
		u1,
		v1,
		shader.material.emissive_texcoord == 1,
		shader.material.emissive_transform,
		derivatives,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_occlusion := sample_slot_rgb(
		shader.occlusion_texture,
		u,
		v,
		u1,
		v1,
		shader.material.occlusion_texcoord == 1,
		shader.material.occlusion_transform,
		derivatives,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)

	base_u, base_v := u, v
	if shader.material.base_texcoord == 1 {
		base_u, base_v = u1, v1
	}

	apply_uv_transform(&base_u, &base_v, shader.material.base_transform)
	sampled_alpha: [4]f32 = {1, 1, 1, 1}
	if shader.material.alpha_mode != .Opaque {
		packed_alpha := texture.sample_trilinear_quad4(shader.texture, base_u, base_v, derivatives)
		for lane in 0 ..< 4 {
			sampled_alpha[lane] = f32((packed_alpha[lane] >> 24) & 0xFF) / 255
		}
	}

	sampled_coat := sample_slot_rgb(
		shader.clearcoat_texture,
		u,
		v,
		u1,
		v1,
		shader.material.clearcoat_texcoord == 1,
		shader.material.clearcoat_transform,
		derivatives,
		{{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}},
	)
	sampled_coat_rough := sample_slot_rgb(
		shader.clearcoat_roughness_texture,
		u,
		v,
		u1,
		v1,
		shader.material.coat_rough_texcoord == 1,
		shader.material.coat_rough_transform,
		derivatives,
		{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}},
	)
	sampled_specular := sample_slot_rgb(
		shader.specular_texture,
		u,
		v,
		u1,
		v1,
		shader.material.specular_texcoord == 1,
		shader.material.specular_transform,
		derivatives,
		{{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}},
	)
	sampled_spec_color := sample_slot_rgb(
		shader.specular_color_texture,
		u,
		v,
		u1,
		v1,
		shader.material.specular_color_texcoord == 1,
		shader.material.specular_color_transform,
		derivatives,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_sheen_color := sample_slot_rgb(
		shader.sheen_color_texture,
		u,
		v,
		u1,
		v1,
		shader.material.sheen_color_texcoord == 1,
		shader.material.sheen_color_transform,
		derivatives,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_irid := sample_slot_rgb(
		shader.iridescence_texture,
		u,
		v,
		u1,
		v1,
		shader.material.iridescence_texcoord == 1,
		shader.material.iridescence_transform,
		derivatives,
		{{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}},
	)
	sampled_transmission := sample_slot_rgb(
		shader.transmission_factor_texture,
		u,
		v,
		u1,
		v1,
		shader.material.transmission_texcoord == 1,
		shader.material.transmission_transform,
		derivatives,
		{{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}},
	)
	sampled_irid_thick := sample_slot_rgb(
		shader.iridescence_thickness_texture,
		u,
		v,
		u1,
		v1,
		shader.material.iridescence_thickness_texcoord == 1,
		shader.material.iridescence_thickness_transform,
		derivatives,
		{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}},
	)
	sampled_aniso := sample_slot_rgb(
		shader.anisotropy_texture,
		u,
		v,
		u1,
		v1,
		shader.material.anisotropy_texcoord == 1,
		shader.material.anisotropy_transform,
		derivatives,
		{{0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}},
	)

	// glTF sheenRoughnessTexture reads the A channel of the packed texel.
	sampled_sheen_rough_a := [4]f32{1, 1, 1, 1}
	{
		packed := sample_slot_packed(
			shader.sheen_roughness_texture,
			u,
			v,
			u1,
			v1,
			shader.material.sheen_roughness_texcoord == 1,
			shader.material.sheen_roughness_transform,
			derivatives,
			{0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF},
		)
		for lane in 0 ..< 4 {
			sampled_sheen_rough_a[lane] = f32(packed[lane] >> 24) / 255
		}
	}

	surf_normals := quad_perturb_normals(samples, sampled_normal, use_normal_map)
	resolve_ctx := Pbr_Resolve_Ctx {
		shader                = shader,
		quad                  = quad,
		samples               = samples,
		surf_normals          = surf_normals,
		sampled_base          = sampled_base,
		sampled_mr            = sampled_mr,
		sampled_emissive      = sampled_emissive,
		sampled_alpha         = sampled_alpha,
		sampled_coat          = sampled_coat,
		sampled_coat_rough    = sampled_coat_rough,
		sampled_specular      = sampled_specular,
		sampled_spec_color    = sampled_spec_color,
		sampled_sheen_color   = sampled_sheen_color,
		sampled_sheen_rough_a = sampled_sheen_rough_a,
		sampled_irid          = sampled_irid,
		sampled_transmission  = sampled_transmission,
		sampled_irid_thick    = sampled_irid_thick,
		sampled_aniso         = sampled_aniso,
	}

	resolved_quads, lit_quads := resolve_quad_materials(&resolve_ctx)
	shade_and_store_quad(
		color,
		hdr,
		width,
		shader,
		quad,
		quad_x,
		quad_y,
		samples,
		surf_normals,
		resolved_quads,
		lit_quads,
		sampled_occlusion,
	)
}

// Rasterizer user context for one PBR triangle's quads.
@(private = "file")
Pbr_Draw_Context :: struct {
	color:   []u32,
	hdr:     []f32,
	width:   int,
	shader:  ^Shader,
	a, b, c: raster.Clip_Vertex,
}

store_pbr_samples :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
) {
	u: [4]vmath.Vec2
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}

	derivatives := texture.quad_derivatives(u)
	store_pbr_quad(color, hdr, width, shader, quad, quad_x, quad_y, samples, derivatives)
}

@(private = "file")
draw_pbr_quad_emit :: proc(
	user: ^Pbr_Draw_Context,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	ctx := user
	samples := interpolate_pbr_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	store_pbr_samples(ctx.color, ctx.hdr, ctx.width, ctx.shader, quad, quad_x, quad_y, &samples)
}

// Rasterizes one prepared triangle with the PBR shader into the color and
// depth planes of `fb`, restricted to `region`.
rasterize_prepared_pbr :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	ctx := Pbr_Draw_Context {
		color  = fb.color,
		hdr    = fb.hdr,
		width  = fb.width,
		shader = shader,
		a      = tri.vertices[0],
		b      = tri.vertices[1],
		c      = tri.vertices[2],
	}
	raster.rasterize_triangle_quads(
		Pbr_Draw_Context,
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		draw_pbr_quad_emit,
		region,
		hiz,
	)
}

// Rasterizes one clipped triangle with the PBR shader into the color and
// depth planes of `fb`.
draw_pbr_triangle :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	a, b, c: raster.Clip_Vertex,
	stats: ^Stats_Local = nil,
) {
	inverse_w: [3]f32
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	verts := [3]raster.Clip_Vertex{a, b, c}
	for corner in 0 ..< 3 {
		clip := verts[corner].pos
		inverse_w[corner] = 1 / clip.w
		reverse_z[corner] = clip.z * inverse_w[corner]
		screen[corner] = raster.viewport_to_screen(
			clip.x * inverse_w[corner],
			clip.y * inverse_w[corner],
			fb.width,
			fb.height,
		)
	}

	fixup_backfacing(&verts, &screen, &inverse_w, &reverse_z, shader.material.double_sided)
	setup, err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if err != .None {
		return
	}

	tri := Prepared_Triangle {
		setup    = setup,
		vertices = verts,
	}
	if stats != nil {
		stats.prepared_triangles += 1
	}

	rasterize_prepared_pbr(fb, shader, &tri, raster.FULL_REGION)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh through the PBR path. With chunks, only
// chunks surviving the frustum test are drawn, in order; without chunks
// the loop below is the exact legacy path. Returns false on a clip error.
draw_pbr_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
	diagnostics: ^Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
) -> bool {
	local: Stats_Local
	triangle_count := len(mesh.indices) / 3
	if len(chunks) == 0 {
		for triangle_index in 0 ..< triangle_count {
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}

		diagnostics_merge(&local, diagnostics)
		return true
	}
	for chunk in chunks {
		local.source_chunks += 1
		if assets.chunk_outside_clip_frustum(shader.model_view_projection, chunk, 1.0) {
			local.frustum_rejected_chunks += 1
			continue
		}

		_ = assets.chunk_distance_to(chunk, lod)
		for triangle_index in chunk.first_triangle ..< min(chunk.first_triangle + chunk.triangle_count, triangle_count) {
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

@(private = "file")
draw_pbr_triangle_indexed :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
	triangle_index: int,
	stats: ^Stats_Local,
) -> bool {
	fan: raster.Clip_Fan
	ok := clip_source_triangle(Shader, vertex, shader, mesh, triangle_index, 1, &fan, stats)
	if !ok {
		return false
	}
	for clipped in 0 ..< fan.count {
		tri := fan.triangles[clipped]
		draw_pbr_triangle(fb, shader, tri[0], tri[1], tri[2], stats)
	}
	return true
}
