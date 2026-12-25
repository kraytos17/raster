package floor

import "core:math"
import simd "core:simd"
import "src:memory/texture"
import "src:pbr"
import "src:vmath"
import "src:wide"

// Samples one material texture, or returns `fallback` when the slot is empty.
// Inlined, so an empty slot costs only the check: most materials bind few.
@(private)
sample_slot_rgb :: #force_inline proc(
	tex: ^texture.Texture2D,
	u, v, u1, v1: [4]f32,
	use_uv1: bool,
	transform: pbr.Uv_Transform,
	derivatives: [2]texture.Quad_Derivatives,
	fallback: [4]vmath.Vec3,
	cache: ^texture.Footprint_Cache,
) -> [4]vmath.Vec3 {
	if tex == nil {
		return fallback
	}

	if use_uv1 {
		return sample_bound_rgb(tex, u1, v1, transform, derivatives[1], cache)
	}
	return sample_bound_rgb(tex, u, v, transform, derivatives[0], cache)
}

@(private = "file")
sample_bound_rgb :: #force_no_inline proc(
	tex: ^texture.Texture2D,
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
	tex: ^texture.Texture2D,
	u, v, u1, v1: [4]f32,
	use_uv1: bool,
	transform: pbr.Uv_Transform,
	derivatives: [2]texture.Quad_Derivatives,
	fallback: [4]u32,
	cache: ^texture.Footprint_Cache,
) -> [4]u32 {
	if tex == nil {
		return fallback
	}

	su, sv := u, v
	set := 0
	if use_uv1 {
		su, sv = u1, v1
		set = 1
	}

	apply_uv_transform(&su, &sv, transform)
	return texture.sample_trilinear_quad4(
		tex,
		su,
		sv,
		transform_derivatives(derivatives[set], transform),
		cache,
	)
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

// The draw-constant part of every pixel's material: saturated factors and
// resolved UV transforms, with no texture applied.
pbr_draw_material :: proc(shader: ^Shader) -> pbr.Material {
	return pbr.resolve_textured_material(shader.material, {1, 1, 1}, {}, false)
}

// The material fields that can differ between pixels of one draw.
Surface :: struct {
	base_color, emissive, specular_color, sheen_color:          vmath.Vec3,
	metallic, roughness, alpha, clearcoat, clearcoat_roughness: f32,
	specular_factor, sheen_roughness, iridescence:              f32,
	transmission, iridescence_thickness, anisotropy:            f32,
	anisotropy_direction:                                       vmath.Vec2,
}

// Writes one pixel's fields over the draw material.
apply_surface :: proc(material: ^pbr.Material, surface: ^Surface) {
	material.base_color = surface.base_color
	material.metallic = surface.metallic
	material.perceptual_roughness = surface.roughness
	material.emissive = surface.emissive
	material.specular_color_factor = surface.specular_color
	material.sheen_color_factor = surface.sheen_color
	material.alpha = surface.alpha
	material.clearcoat = surface.clearcoat
	material.clearcoat_roughness = surface.clearcoat_roughness
	material.specular_factor = surface.specular_factor
	material.sheen_roughness_factor = surface.sheen_roughness
	material.iridescence = surface.iridescence
	material.transmission = surface.transmission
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
			ctx.sampled_base[lane],
			ctx.sampled_mr[lane],
			shader.metallic_roughness_texture != nil,
		)

		color := ctx.samples[lane].color
		surface := &surfaces[lane]
		surface^ = {
			base_color            = base_color * vmath.Vec3{color.x, color.y, color.z},
			metallic              = metallic,
			roughness             = roughness,
			emissive              = base.emissive * ctx.sampled_emissive[lane],
			alpha                 = base.alpha * ctx.sampled_alpha[lane],
			clearcoat             = vmath.saturate(base.clearcoat * ctx.sampled_coat[lane].z),
			clearcoat_roughness   = vmath.saturate(
				base.clearcoat_roughness * ctx.sampled_coat_rough[lane].y,
			),
			specular_factor       = vmath.saturate(
				base.specular_factor * ctx.sampled_specular[lane].z,
			),
			specular_color        = base.specular_color_factor * ctx.sampled_spec_color[lane],
			sheen_color           = base.sheen_color_factor * ctx.sampled_sheen_color[lane],
			sheen_roughness       = vmath.saturate(
				base.sheen_roughness_factor * ctx.sampled_sheen_rough_a[lane],
			),
			iridescence           = base.iridescence,
			transmission          = base.transmission,
			iridescence_thickness = base.iridescence_thickness,
			anisotropy            = base.anisotropy,
			anisotropy_direction  = base.anisotropy_direction,
		}
		if shader.iridescence_texture != nil {
			surface.iridescence = vmath.saturate(surface.iridescence * ctx.sampled_irid[lane].x)
		}
		if shader.transmission_factor_texture != nil {
			surface.transmission = vmath.saturate(
				surface.transmission * ctx.sampled_transmission[lane].x,
			)
		}
		if shader.iridescence_thickness_texture != nil {
			surface.iridescence_thickness = vmath.lerp(
				base.iridescence_thickness_minimum,
				base.iridescence_thickness_maximum,
				ctx.sampled_irid_thick[lane].y,
			)
		}
		if shader.anisotropy_texture != nil {
			surface.anisotropy = vmath.saturate(surface.anisotropy * ctx.sampled_aniso[lane].z)

			aniso_dir2 := vmath.Vec2 {
				ctx.sampled_aniso[lane].x * 2 - 1,
				ctx.sampled_aniso[lane].y * 2 - 1,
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
		eu, ev := wide.octahedral_encode(
			simd.from_array(snx),
			simd.from_array(sny),
			simd.from_array(snz),
		)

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

		sampled_irradiance := texture.sample_environment_base_quad4(&ibl.irradiance, env_u, env_v)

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
			env_specular = texture.sample_environment_quad4(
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
					coat_factors[lane] = surfaces[lane].clearcoat
					coat_roughs[lane] = surfaces[lane].clearcoat_roughness
					coat_lods[lane] = pbr.env_specular_lod(
						coat_roughs[lane],
						len(ibl.specular.levels),
					)
				}

				sampled_coat_env := texture.sample_environment_quad4(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lods,
				)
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
				sampled_coat1 := texture.sample_environment_quad4(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lod,
				)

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
shade_and_store_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	visible: u32,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
	surf_normals: [4]vmath.Vec3,
	base: ^pbr.Material,
	surfaces: [4]Surface,
	sun_visibility: [4]f32,
	sampled_occlusion: [4]vmath.Vec3,
) {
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
		pixel := (quad_y + (lane >> 1)) * width + quad_x + (lane & 1)
		store_pbr_pixel(color, hdr, pixel, base.alpha_mode, shaded, surface.alpha)
	}
}

// Writes one shaded pixel to the HDR plane, or encoded to `color` without one.
@(private)
store_pbr_pixel :: #force_inline proc(
	color: []u32,
	hdr: []f32,
	pixel: int,
	mode: pbr.Alpha_Mode,
	shaded: vmath.Vec3,
	a: f32,
) {
	if hdr != nil {
		index := pixel * 3
		if mode == .Blend {
			hdr[index] = shaded.x * a + hdr[index] * (1 - a)
			hdr[index + 1] = shaded.y * a + hdr[index + 1] * (1 - a)
			hdr[index + 2] = shaded.z * a + hdr[index + 2] * (1 - a)
		} else {
			hdr[index] = shaded.x
			hdr[index + 1] = shaded.y
			hdr[index + 2] = shaded.z
		}
		return
	}
	if mode == .Blend {
		// Blending needs the unquantized channels.
		sr := texture.linear_to_srgb(shaded.x) * 255
		sg := texture.linear_to_srgb(shaded.y) * 255
		sb := texture.linear_to_srgb(shaded.z) * 255
		dst := color[pixel]
		dr := f32((dst >> 16) & 0xFF)
		dg := f32((dst >> 8) & 0xFF)
		db := f32(dst & 0xFF)
		color[pixel] = texture.pack_channels(
			{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
		)
	} else {
		color[pixel] =
			0xFF000000 |
			texture.encode_srgb_byte(shaded.x) << 16 |
			texture.encode_srgb_byte(shaded.y) << 8 |
			texture.encode_srgb_byte(shaded.z)
	}
}

// Textured PBR store for one or two quads of a draw, in SIMD lanes where the
// material allows. Two cost much less than twice one.
@(private)
store_pbr_quads :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quads: []Shading_Quad,
) {
	if pbr_core_eligible(shader, base) {
		store_pbr_quads8(color, hdr, width, shader, base, quads)
		return
	}
	for &quad in quads {
		store_pbr_quad_scalar(color, hdr, width, shader, base, &quad)
	}
}

// Covers every material, one pixel at a time: base/MR/normal RGB gathers,
// tangent-space perturb, per-lane resolve and shadow test, then IBL
// (irradiance, per-lane-LOD specular, coat lobe) and shade. The reference for
// store_pbr_quads8.
@(private)
store_pbr_quad_scalar :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quad: ^Shading_Quad,
) {
	samples, derivatives := quad.samples, quad.derivatives
	// Material textures usually share size and coordinates.
	footprints: texture.Footprint_Cache
	u, v := simd.to_array(samples.uv.x), simd.to_array(samples.uv.y)
	u1, v1 := simd.to_array(samples.uv1.x), simd.to_array(samples.uv1.y)
	pixels := unload_samples(samples)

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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
	)

	base_u, base_v := u, v
	if shader.material.base_texcoord == 1 {
		base_u, base_v = u1, v1
	}

	apply_uv_transform(&base_u, &base_v, shader.material.base_transform)
	sampled_alpha: [4]f32 = {1, 1, 1, 1}
	if shader.material.alpha_mode != .Opaque {
		packed_alpha := texture.sample_trilinear_quad4(
			shader.texture,
			base_u,
			base_v,
			transform_derivatives(
				derivatives[1 if shader.material.base_texcoord == 1 else 0],
				shader.material.base_transform,
			),
			&footprints,
		)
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
		&footprints,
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
			&footprints,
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

	surfaces, sun_visibility := resolve_quad_materials(&resolve_ctx)
	shade_and_store_quad(
		color,
		hdr,
		width,
		shader,
		quad.visible,
		quad.x,
		quad.y,
		&pixels,
		surf_normals,
		base,
		surfaces,
		sun_visibility,
		sampled_occlusion,
	)
}
