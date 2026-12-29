package shade

import "core:math"
import "core:simd"
import "src:environment"
import "src:pbr"
import "src:raster"
import "src:shadow"
import "src:texture"
import "src:vmath"
import "src:wide"

// One quad's three channels (R, G, B of four pixels) widened to eight lanes.
@(private = "file")
quad_widen :: proc(quad: [3][4]f32) -> Vec8x3 {
	lanes := transmute([3]simd.f32x4)quad
	return join3(lanes, lanes)
}

// Where the pixels of one quad go.
@(private)
Quad_Target :: struct {
	color:       []u32,
	hdr:         [][3]f32,
	width, x, y: int,
	depth:       []f32, // set for alpha masks
	z:           [4]f32,
}

@(private)
shade_and_store_quad :: proc(
	target: Quad_Target,
	ctx: ^Pbr_Resolve_Ctx,
	surfaces: [4]Surface,
	sun_visibility: [4]f32,
	sampled_occlusion: [4]vmath.Vec3,
) {
	shader, visible, samples, base := ctx.shader, ctx.visible, ctx.samples, ctx.base
	surf_normals := ctx.surf_normals
	irradiance, env_specular, dfg, coat_light := gather_ibl_environment(
		shader,
		visible,
		samples,
		surf_normals,
		surfaces,
	)

	surfaces := surfaces
	occlusion: [4]f32
	for lane in 0 ..< 4 {
		occlusion[lane] = vmath.saturate(
			1 + (sampled_occlusion[lane].x - 1) * base.occlusion_strength,
		)
	}

	material := base^
	for lane in 0 ..< 4 {
		if visible & (1 << uint(lane)) == 0 {
			continue
		}

		surface := &surfaces[lane]
		if base.alpha_mode == .Mask && surface.alpha < base.alpha_cutoff {
			continue
		}

		apply_surface(&material, surface)
		shaded := shade_pbr(
			shader,
			material,
			samples[lane].position,
			surf_normals[lane],
			samples[lane].tangent,
			sun_visibility[lane],
			irradiance[lane],
			env_specular[lane],
			dfg[lane],
			coat_light[lane],
			occlusion[lane],
		)

		pixel := (target.y + (lane >> 1)) * target.width + target.x + (lane & 1)
		if target.depth != nil {
			target.depth[pixel] = target.z[lane]
		}
		store_pbr_pixel(target.color, target.hdr, pixel, base.alpha_mode, shaded, surface.alpha)
	}
}
// Covers every material, one pixel at a time: base/MR/normal RGB gathers,
// tangent-space perturb, per-lane resolve and shadow test, then IBL
// (irradiance, per-lane-LOD specular, coat lobe) and shade. The reference for
// store_pbr_quads.
@(private)
store_pbr_quad_scalar :: proc(
	color: []u32,
	hdr: [][3]f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quad: ^Shading_Quad,
) {
	samples := quad.samples
	textures := Quad_Textures {
		uvs         = {
			{simd.to_array(samples.uv.x), simd.to_array(samples.uv.y)},
			{simd.to_array(samples.uv1.x), simd.to_array(samples.uv1.y)},
		},
		derivatives = quad.derivatives,
	}

	pixels := unload_samples(samples)
	// What a slot with no texture reads: the factor alone, in the channels
	// each slot uses.
	fallback_by_slot: [pbr.Texture_Slot]vmath.Vec3 = #partial {
		.Base_Color            = {1, 1, 1},
		.Emissive              = {1, 1, 1},
		.Occlusion             = {1, 1, 1},
		.Specular_Color        = {1, 1, 1},
		.Sheen_Color           = {1, 1, 1},
		.Clearcoat             = {0, 0, 1},
		.Clearcoat_Roughness   = {0, 1, 0},
		.Retroreflection       = {1, 0, 0},
		.Iridescence           = {1, 0, 0},
		.Transmission          = {1, 0, 0},
		.Iridescence_Thickness = {0, 1, 0},
		.Thickness             = {0, 1, 0},
		.Anisotropy            = {0.5, 0.5, 1},
	}

	sampled: [pbr.Texture_Slot][4]vmath.Vec3
	for slot in pbr.Texture_Slot {
		fallback := fallback_by_slot[slot]
		sampled[slot] = sample_slot_quad(
			&textures,
			shader.textures[slot],
			shader.material.texcoords[slot],
			&shader.material.transforms[slot],
			{fallback, fallback, fallback, fallback},
		)
	}

	use_normal_map := shader.textures[.Normal] != nil
	sampled_normal := sampled[.Normal]
	sampled_occlusion := sampled[.Occlusion]
	sampled_alpha: [4]f32 = {1, 1, 1, 1}
	if shader.material.alpha_mode != .Opaque {
		set := 1 if shader.material.texcoords[.Base_Color] == 1 else 0
		uv := textures.uvs[set]
		apply_uv_transform(&uv[0], &uv[1], shader.material.transforms[.Base_Color])
		packed_alpha := texture.sample_trilinear_quad4(
			shader.textures[.Base_Color],
			uv[0],
			uv[1],
			transform_derivatives(
				textures.derivatives[set],
				shader.material.transforms[.Base_Color],
			),
			&textures.footprints,
		)
		for lane in 0 ..< 4 {
			sampled_alpha[lane] = f32((packed_alpha[lane] >> 24) & 0xFF) / 255
		}
	}

	sampled_specular_a := [4]f32{1, 1, 1, 1}
	{
		packed := sample_slot_packed(
			&textures,
			shader.textures[.Specular],
			shader.material.texcoords[.Specular],
			&shader.material.transforms[.Specular],
			{0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF},
		)
		for lane in 0 ..< 4 {
			sampled_specular_a[lane] = f32(packed[lane] >> 24) / 255
		}
	}
	// glTF sheenRoughnessTexture reads the A channel of the packed texel.
	sampled_sheen_rough_a := [4]f32{1, 1, 1, 1}
	{
		packed := sample_slot_packed(
			&textures,
			shader.textures[.Sheen_Roughness],
			shader.material.texcoords[.Sheen_Roughness],
			&shader.material.transforms[.Sheen_Roughness],
			{0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF},
		)
		for lane in 0 ..< 4 {
			sampled_sheen_rough_a[lane] = f32(packed[lane] >> 24) / 255
		}
	}

	surf_normals := quad_perturb_normals(&pixels, sampled_normal, use_normal_map)
	resolve_ctx := Pbr_Resolve_Ctx {
		shader                = shader,
		base                  = base,
		visible               = quad.visible,
		samples               = &pixels,
		surf_normals          = surf_normals,
		sampled               = sampled,
		sampled_alpha         = sampled_alpha,
		sampled_specular_a    = sampled_specular_a,
		sampled_sheen_rough_a = sampled_sheen_rough_a,
	}

	surfaces, sun_visibility := resolve_quad_materials(&resolve_ctx)
	shade_and_store_quad(
		{
			color = color,
			hdr = hdr,
			width = width,
			x = quad.x,
			y = quad.y,
			depth = quad.depth,
			z = quad.z,
		},
		&resolve_ctx,
		surfaces,
		sun_visibility,
		sampled_occlusion,
	)
}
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

			reflection := [3]simd.f32x4{rnx, rny, rnz}
			shares := open_share8(
				shader.openness,
				quad_widen(position),
				quad_widen(normal),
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
					shares := simd.to_array(
						open_share8(
							shader.openness,
							quad_widen(position),
							quad_widen(normal),
							quad_widen(view),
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
			if shader.textures[.Clearcoat] != nil || shader.textures[.Clearcoat_Roughness] != nil {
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

		pox, poy, poz := wide.perturb_normals(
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
	base:                  ^pbr.Material,
	visible:               u32,
	samples:               ^[4]Pbr_Sample,
	surf_normals:          [4]vmath.Vec3,
	sampled:               [pbr.Texture_Slot][4]vmath.Vec3,
	sampled_alpha:         [4]f32,
	sampled_specular_a:    [4]f32,
	sampled_sheen_rough_a: [4]f32,
}

// The material fields that can differ between pixels of one draw.
Surface :: struct {
	base_color, emissive, specular_color, sheen_color:          vmath.Vec3,
	metallic, roughness, alpha, clearcoat, clearcoat_roughness: f32,
	specular_factor, sheen_roughness, iridescence:              f32,
	transmission, iridescence_thickness, anisotropy, thickness: f32,
	retroreflection:                                            f32,
	anisotropy_direction:                                       vmath.Vec2,
}

// Writes one pixel's fields over the draw material.
apply_surface :: proc(material: ^pbr.Material, surface: ^Surface) {
	material.base_color = surface.base_color
	material.metallic = surface.metallic
	material.perceptual_roughness = surface.roughness
	material.emissive = surface.emissive
	material.specular_color_factor = surface.specular_color
	material.retroreflection = surface.retroreflection
	material.sheen_color_factor = surface.sheen_color
	material.alpha = surface.alpha
	material.clearcoat = surface.clearcoat
	material.clearcoat_roughness = surface.clearcoat_roughness
	material.specular_factor = surface.specular_factor
	material.sheen_roughness_factor = surface.sheen_roughness
	material.iridescence = surface.iridescence
	material.transmission = surface.transmission
	material.thickness = surface.thickness
	material.iridescence_thickness = surface.iridescence_thickness
	material.anisotropy = surface.anisotropy
	material.anisotropy_direction = surface.anisotropy_direction
}

@(private)
resolve_quad_materials :: proc(
	ctx: ^Pbr_Resolve_Ctx,
) -> (
	surfaces: [4]Surface,
	sun_visibility: [4]f32,
) {
	shader := ctx.shader
	aniso_cos := math.cos(shader.material.anisotropy_rotation)
	aniso_sin := math.sin(shader.material.anisotropy_rotation)
	for lane in 0 ..< 4 {
		if ctx.visible & (1 << uint(lane)) == 0 {
			continue
		}

		base := ctx.base
		base_color, metallic, roughness := pbr.textured_surface(
			shader.material,
			ctx.sampled[.Base_Color][lane],
			ctx.sampled[.Metallic_Roughness][lane],
			shader.textures[.Metallic_Roughness] != nil,
		)

		color := ctx.samples[lane].color
		surface := &surfaces[lane]
		surface^ = {
			base_color            = base_color * vmath.Vec3{color.x, color.y, color.z},
			metallic              = metallic,
			roughness             = roughness,
			emissive              = base.emissive * ctx.sampled[.Emissive][lane],
			alpha                 = base.alpha * ctx.sampled_alpha[lane],
			clearcoat             = vmath.saturate(
				base.clearcoat * ctx.sampled[.Clearcoat][lane].z,
			),
			clearcoat_roughness   = vmath.saturate(
				base.clearcoat_roughness * ctx.sampled[.Clearcoat_Roughness][lane].y,
			),
			specular_factor       = vmath.saturate(
				base.specular_factor * ctx.sampled_specular_a[lane],
			),
			specular_color        = base.specular_color_factor * ctx.sampled[.Specular_Color][lane],
			retroreflection       = vmath.saturate(
				base.retroreflection * ctx.sampled[.Retroreflection][lane].x,
			),
			sheen_color           = base.sheen_color_factor * ctx.sampled[.Sheen_Color][lane],
			sheen_roughness       = vmath.saturate(
				base.sheen_roughness_factor * ctx.sampled_sheen_rough_a[lane],
			),
			iridescence           = base.iridescence,
			transmission          = base.transmission,
			thickness             = base.thickness,
			iridescence_thickness = base.iridescence_thickness,
			anisotropy            = base.anisotropy,
			anisotropy_direction  = base.anisotropy_direction,
		}
		if shader.textures[.Iridescence] != nil {
			surface.iridescence = vmath.saturate(
				surface.iridescence * ctx.sampled[.Iridescence][lane].x,
			)
		}
		if shader.textures[.Transmission] != nil {
			surface.transmission = vmath.saturate(
				surface.transmission * ctx.sampled[.Transmission][lane].x,
			)
		}
		if shader.textures[.Thickness] != nil {
			surface.thickness = base.thickness * ctx.sampled[.Thickness][lane].y
		}
		if shader.textures[.Iridescence_Thickness] != nil {
			surface.iridescence_thickness = vmath.lerp(
				base.iridescence_thickness_minimum,
				base.iridescence_thickness_maximum,
				ctx.sampled[.Iridescence_Thickness][lane].y,
			)
		}
		if shader.textures[.Anisotropy] != nil {
			surface.anisotropy = vmath.saturate(
				surface.anisotropy * ctx.sampled[.Anisotropy][lane].z,
			)
			aniso_dir2 := vmath.Vec2 {
				ctx.sampled[.Anisotropy][lane].x * 2 - 1,
				ctx.sampled[.Anisotropy][lane].y * 2 - 1,
			}

			aniso_len2 := aniso_dir2.x * aniso_dir2.x + aniso_dir2.y * aniso_dir2.y
			if aniso_len2 > 0 {
				aniso_inv_len := 1 / math.sqrt(aniso_len2)
				aniso_dir2 = {aniso_dir2.x * aniso_inv_len, aniso_dir2.y * aniso_inv_len}
				surface.anisotropy_direction = {
					aniso_cos * aniso_dir2.x - aniso_sin * aniso_dir2.y,
					aniso_sin * aniso_dir2.x + aniso_cos * aniso_dir2.y,
				}
			}
		}
		sun_visibility[lane] = shadow_visibility(
			shader,
			&ctx.samples[lane],
			ctx.surf_normals[lane],
		)
	}
	return surfaces, sun_visibility
}
// One pixel of Quad_Samples, for shading a pixel at a time.
Pbr_Sample :: struct {
	uv:       vmath.Vec2,
	normal:   vmath.Vec3,
	position: vmath.Vec3,
	light:    vmath.Vec4,
	tangent:  vmath.Vec4,
	color:    vmath.Vec4,
	uv1:      vmath.Vec2,
}

@(private)
unload_samples :: proc(samples: ^Quad_Samples) -> [4]Pbr_Sample {
	lanes := (^[QUAD_SAMPLE_COUNT][4]f32)(samples)
	pixels: [4][QUAD_SAMPLE_COUNT]f32
	for lane in 0 ..< 4 {
		for i in 0 ..< QUAD_SAMPLE_COUNT {
			pixels[lane][i] = lanes[i][lane]
		}
	}
	return transmute([4]Pbr_Sample)pixels
}

// Single-sample shadow test with an inner normalize, matching
// FloorShader::shadow_lit. shadow_lit_lanes is the same test in SIMD lanes.
shadow_lit :: proc(shader: ^Shader, light_clip: vmath.Vec4, normal: vmath.Vec3) -> bool {
	depth_map, is_map := shader.shadow.(^shadow.Map)
	if !is_map || light_clip.w <= 0 {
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

	sample := raster.viewport_to_screen(ndc_x, ndc_y, shadow.MAP_SIZE, shadow.MAP_SIZE)
	size := f32(shadow.MAP_SIZE)
	if sample.x < 0 || sample.y < 0 || sample.x >= size || sample.y >= size {
		return true
	}

	ix := int(sample.x)
	iy := int(sample.y)
	texel := depth_map.depth[iy * shadow.MAP_SIZE + ix]
	dot := vmath.dot(vmath.normalize(normal), shader.sun_direction)
	slope := 1 - max(dot, 0)
	bias := shader.shadow_bias + shader.shadow_slope * slope
	return ndc_z + bias >= texel
}

// Sun visibility of one PBR pixel: 0 or 1 from the single-sample test, or the
// filtered fraction when a soft shadow is bound.
shadow_visibility :: proc(
	shader: ^Shader,
	sample: ^Pbr_Sample,
	shading_normal: vmath.Vec3,
) -> f32 {
	if soft, ok := shader.shadow.(^shadow.Soft); ok {
		return shadow.soft_visibility(
			soft,
			sample.light,
			vmath.normalize(sample.normal),
			shader.sun_direction,
		)
	}
	return 1 if shadow_lit(shader, sample.light, shading_normal) else 0
}

// Ambient plus one sun-lit Cook-Torrance lobe with split-sum IBL. The
// irradiance fill replaces the flat ambient when an environment is bound;
// with none bound the caller passes a uniform-ambient irradiance and zero
// specular/coat, which keeps the flat-ambient result bit-identical.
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
	visibility: f32,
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
	// Light that passes through a surface is not scattered back by it.
	transmits := resolved.transmission > 0 && shader.background != nil
	diffuse_weight := 1 - vmath.saturate(resolved.transmission) if transmits else 1
	sun_radiance := shader.sun_radiance
	direct := pbr.evaluate_direct(
		resolved,
		n,
		view,
		shader.sun_direction,
		sun_radiance,
		visibility,
		tangent,
		diffuse_weight,
		shader.sun_gloss,
	)
	for pl in shader.punctual {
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
				diffuse_weight,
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
					diffuse_weight,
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
						diffuse_weight,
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
	if transmission_amount > 0 && shader.background != nil {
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

		// Through a volume the ray runs its thickness. A thin wall absorbs
		// nothing, and shifts what is behind it only slightly.
		volume := resolved.thickness > 0
		probe_dist :=
			resolved.thickness if volume else vmath.length(shader.eye_position - position) * 0.02
		if probe_dist > 0 {
			probe := position + refr * probe_dist
			clip := vmath.mul_mat_vec(shader.model_view_projection, {probe.x, probe.y, probe.z, 1})
			if clip.w > 0 {
				suv := vmath.Vec2{clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5}
				tt := shader.background
				rough := vmath.saturate(resolved.perceptual_roughness)
				lod_t := rough * rough * f32(len(tt.levels) - 1)
				sampled := texture.sample_trilinear_linear(tt, suv.x, suv.y, lod_t)
				att := vmath.Vec3{1, 1, 1}
				if volume && resolved.attenuation_distance > 0 {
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
// Samples one material texture, or returns `fallback` when the slot is empty.
// Inlined, so an empty slot costs only the check: most materials bind few.
@(private)
sample_slot_quad :: #force_inline proc(
	textures: ^Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
	fallback: [4]vmath.Vec3,
) -> [4]vmath.Vec3 {
	if tex == nil {
		return fallback
	}

	set := 1 if texcoord == 1 else 0
	uv := textures.uvs[set]
	return sample_bound_rgb(
		tex,
		uv[0],
		uv[1],
		transform^,
		textures.derivatives[set],
		&textures.footprints,
	)
}

@(private = "file")
sample_bound_rgb :: #force_no_inline proc(
	tex: ^texture.Texture,
	u, v: [4]f32,
	transform: pbr.Uv_Transform,
	derivatives: texture.Quad_Derivatives,
	cache: ^texture.Footprint_Cache,
) -> [4]vmath.Vec3 {
	su, sv := u, v
	apply_uv_transform(&su, &sv, transform)
	return texture.sample_trilinear_rgb_quad4(
		tex,
		su,
		sv,
		transform_derivatives(derivatives, transform),
		cache,
	)
}

@(private)
sample_slot_packed :: #force_inline proc(
	textures: ^Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
	fallback: [4]u32,
) -> [4]u32 {
	if tex == nil {
		return fallback
	}

	set := 1 if texcoord == 1 else 0
	uv := textures.uvs[set]
	apply_uv_transform(&uv[0], &uv[1], transform^)
	return texture.sample_trilinear_quad4(
		tex,
		uv[0],
		uv[1],
		transform_derivatives(textures.derivatives[set], transform^),
		&textures.footprints,
	)
}
@(private)
is_finite_f32 :: proc(value: f32) -> bool {
	return !is_nan_f32(value) && !is_inf_f32(value)
}
