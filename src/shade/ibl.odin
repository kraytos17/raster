package shade

import "core:simd"
import "src:environment"
import "src:pbr"
import "src:vmath"
import "src:wide"

@(private)
gather_ibl_environment :: proc(
	shader: ^Shader,
	visible: u32,
	samples: ^[4]Pbr_Sample,
	surf_normals: [4]vmath.Vec3,
	surfaces: [4]Surface,
) -> (
	irradiance: [4]vmath.Vec3,
	env_specular: [4]vmath.Vec3,
	dfg: [4]vmath.Vec2,
	coat_light: [4]vmath.Vec3,
) {
	ambient_irradiance := vmath.Vec3{shader.ambient, shader.ambient, shader.ambient}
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
			if visible & (1 << uint(lane)) == 0 {
				continue
			}

			sn := vmath.normalize(surf_normals[lane])
			vd := vmath.normalize(shader.eye_position - samples[lane].position)
			shading_normal[lane] = sn
			view_direction[lane] = vd
			view_dot[lane] = vmath.dot(sn, vd)
			rough[lane] = surfaces[lane].roughness
			snx[lane], sny[lane], snz[lane] = sn.x, sn.y, sn.z
			vdx[lane], vdy[lane], vdz[lane] = vd.x, vd.y, vd.z
		}

		dfg_x, dfg_y := wide.brdf_dfg(simd.from_array(view_dot), simd.from_array(rough))
		rnx, rny, rnz := wide.reflection(
			simd.from_array(snx),
			simd.from_array(sny),
			simd.from_array(snz),
			simd.from_array(vdx),
			simd.from_array(vdy),
			simd.from_array(vdz),
			simd.from_array(view_dot),
		)

		share: [4]f32
		if shader.openness != nil {
			position, normal: [3][4]f32
			for sample, lane in samples {
				for c in 0 ..< 3 {
					position[c][lane], normal[c][lane] = sample.position[c], sample.normal[c]
				}
			}

			twice :: proc(quad: [3][4]f32) -> Vec8x3 {
				lanes := transmute([3]simd.f32x4)quad
				return join3(lanes, lanes)
			}

			reflection := [3]simd.f32x4{rnx, rny, rnz}
			shares := open_share8(
				shader.openness,
				twice(position),
				twice(normal),
				join3(reflection, reflection),
			)
			for &value, lane in share {
				value = simd.to_array(shares)[lane]
			}
		}

		block :: proc(
			shader: ^Shader,
			light: ^[4]vmath.Vec3,
			irradiance: [4]vmath.Vec3,
			share: [4]f32,
		) {
			if shader.openness == nil {
				return
			}
			for &color, lane in light {
				for c in 0 ..< 3 {
					color[c] = blocked(color[c], irradiance[lane][c], share[lane])
				}
			}
		}

		map_x, map_z := environment.into_map(ibl.turn, simd.from_array(snx), simd.from_array(snz))
		eu, ev := wide.octahedral_encode(map_x, simd.from_array(sny), map_z)
		rnx, rnz = environment.into_map(ibl.turn, rnx, rnz)
		su, sv := wide.octahedral_encode(rnx, rny, rnz)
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

		sampled_irradiance := environment.sample_base_quad4(&ibl.irradiance, env_u, env_v)
		do_specular := shader.material.env_specular_scale != 0
		spec_lods: [4]f32
		for lane in 0 ..< 4 {
			if visible & (1 << uint(lane)) == 0 {
				continue
			}

			irradiance[lane] = sampled_irradiance[lane]
			if do_specular {
				spec_lods[lane] = pbr.env_specular_lod(
					surfaces[lane].roughness,
					len(ibl.specular.levels),
				)
			}
		}
		if do_specular {
			env_specular = environment.sample_quad4(&ibl.specular, spec_u1, spec_v1, spec_lods)
			block(shader, &env_specular, irradiance, share)
			// Mirrored about the normal and reflected again, the view looks back at
			// itself.
			retro := false
			for surface, lane in surfaces {
				retro ||= visible & (1 << uint(lane)) != 0 && surface.retroreflection > 0
			}
			if retro {
				back_x, back_z := environment.into_map(
					ibl.turn,
					simd.from_array(vdx),
					simd.from_array(vdz),
				)

				back_u, back_v := wide.octahedral_encode(back_x, simd.from_array(vdy), back_z)
				back := environment.sample_quad4(
					&ibl.specular,
					simd.to_array(back_u),
					simd.to_array(back_v),
					spec_lods,
				)
				if shader.openness != nil {
					position, normal, view: [3][4]f32
					for sample, lane in samples {
						for c in 0 ..< 3 {
							position[c][lane] = sample.position[c]
							normal[c][lane] = sample.normal[c]
						}
					}

					view = {vdx, vdy, vdz}
					wide_of :: proc(quad: [3][4]f32) -> Vec8x3 {
						lanes := transmute([3]simd.f32x4)quad
						return join3(lanes, lanes)
					}

					shares := simd.to_array(
						open_share8(
							shader.openness,
							wide_of(position),
							wide_of(normal),
							wide_of(view),
						),
					)

					back_share: [4]f32
					for &value, lane in back_share {
						value = shares[lane]
					}
					block(shader, &back, irradiance, back_share)
				}
				for &color, lane in env_specular {
					weight := surfaces[lane].retroreflection
					if weight > 0 {
						color += (back[lane] - color) * weight
					}
				}
			}
		}

		coat_factor := vmath.saturate(shader.material.clearcoat)
		if coat_factor != 0 && do_specular {
			if shader.clearcoat_texture != nil || shader.clearcoat_roughness_texture != nil {
				coat_factors: [4]f32
				coat_roughs: [4]f32
				coat_lods: [4]f32
				for lane in 0 ..< 4 {
					coat_factors[lane] = surfaces[lane].clearcoat
					coat_roughs[lane] = surfaces[lane].clearcoat_roughness
					coat_lods[lane] = pbr.env_specular_lod(
						coat_roughs[lane],
						len(ibl.specular.levels),
					)
				}

				sampled_coat_env := environment.sample_quad4(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lods,
				)

				block(shader, &sampled_coat_env, irradiance, share)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg(
					simd.from_array(view_dot),
					simd.from_array(coat_roughs),
				)

				coat_xx := simd.to_array(coat_dfg_x)
				coat_xy := simd.to_array(coat_dfg_y)
				for lane in 0 ..< 4 {
					if visible & (1 << uint(lane)) == 0 {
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
				sampled_coat1 := environment.sample_quad4(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lod,
				)

				block(shader, &sampled_coat1, irradiance, share)
				coat_vdot := simd.from_array(view_dot)
				coat_rough := simd.f32x4(coat_roughness)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg(coat_vdot, coat_rough)
				coat_xx := simd.to_array(coat_dfg_x)
				coat_xy := simd.to_array(coat_dfg_y)
				for lane in 0 ..< 4 {
					if visible & (1 << uint(lane)) == 0 {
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
	return irradiance, env_specular, dfg, coat_light
}
