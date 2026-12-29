package shade

// Shades one or two quads of physically based pixels, staying in SIMD lanes from
// the texture samples to the framebuffer. Lanes 0 to 3 are the first quad, 4 to
// 7 the second. Every operation keeps the order of the scalar path
// (store_pbr_quad_scalar), so each lane is bit-identical to it.

import "core:math"
import "core:simd"
import environments "src:environment"
import "src:pbr"
import "src:shadow"
import "src:texture"
import "src:vmath"
import "src:wide"

// White where the slot is empty. Inlined, so an empty slot costs one check.
@(private = "file")
sample_slot8 :: #force_inline proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> Vec8x3 {
	if tex == nil {
		return splat3({1, 1, 1})
	}
	return sample_bound8(quads, tex, 1 if texcoord == 1 else 0, transform)
}

@(private = "file")
sample_bound8 :: #force_no_inline proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture,
	set: int,
	transform: ^pbr.Uv_Transform,
) -> Vec8x3 {
	colors: [2]texture.Rgb4
	for &quad, i in quads {
		uv := quad.uvs[set]
		apply_uv_transform(&uv[0], &uv[1], transform^)
		if quad.mixed != nil {
			room: texture.Lane_Derivatives = ---
			colors[i] = texture.sample_trilinear_rgb4_mixed(
				tex,
				uv[0],
				uv[1],
				transform_mixed(&quad.mixed[set], transform^, &room),
				&quad.footprints,
			)
			continue
		}
		colors[i] = texture.sample_trilinear_rgb4(
			tex,
			uv[0],
			uv[1],
			transform_derivatives(quad.derivatives[set], transform^),
			&quad.footprints,
		)
	}
	return join3(colors[0], colors[1])
}

@(private = "file")
sample_alpha8 :: proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> simd.f32x8 {
	alpha: [2][4]f32
	set := 1 if texcoord == 1 else 0
	for &quad, i in quads {
		uv := quad.uvs[set]
		apply_uv_transform(&uv[0], &uv[1], transform^)
		packed: [4]u32
		if quad.mixed != nil {
			room: texture.Lane_Derivatives = ---
			packed = texture.sample_trilinear_quad4_mixed(
				tex,
				uv[0],
				uv[1],
				transform_mixed(&quad.mixed[set], transform^, &room),
				&quad.footprints,
			)
		} else {
			packed = texture.sample_trilinear_quad4(
				tex,
				uv[0],
				uv[1],
				transform_derivatives(quad.derivatives[set], transform^),
				&quad.footprints,
			)
		}
		for lane in 0 ..< 4 {
			alpha[i][lane] = f32(packed[lane] >> 24) / 255
		}
	}
	return simd.from_array(transmute([8]f32)alpha)
}

// The normal-mapped normal, not normalized.
@(private = "file")
mapped_normal8 :: proc(tangent: [4]simd.f32x8, normal, texel: Vec8x3) -> (mapped: Vec8x3) {
	one, two := simd.f32x8(1), simd.f32x8(2)
	mapped.x, mapped.y, mapped.z = wide.perturb_normals(
		normal.x,
		normal.y,
		normal.z,
		tangent.x,
		tangent.y,
		tangent.z,
		tangent.w,
		texel.x * two - one,
		texel.y * two - one,
		texel.z * two - one,
	)
	return mapped
}

// Sun visibility of the visible lanes whose shading normal faces the sun. The
// others get no sunlight anyway, so their shadow lookup is skipped. `unit` is
// the shading normal, `geometric` the one before normal mapping.
@(private = "file")
sun_visibility8 :: proc(
	shader: ^Shader,
	light: [4]simd.f32x8,
	geometric, unit: Vec8x3,
	visible: u32,
) -> (
	visibility: [8]f32,
	any_lit: bool,
) {
	no_l := dot8(unit, splat3(shader.sun_direction))
	facing := simd.lanes_gt(no_l, simd.f32x8(0))
	wanted := visible & u32(transmute(u8)simd.extract_msbs(facing))
	if wanted == 0 {
		return {}, false
	}
	if shader.soft_shadow != nil {
		visibility = shadow.soft_visibility_lanes(
			shader.soft_shadow,
			light,
			unit if shader.normal_map == nil else normalize3(geometric),
			shader.sun_direction,
			wanted,
		)
	} else {
		lit := wanted & u32(transmute(u8)simd.extract_msbs(shadow_lit_lanes(shader, light, no_l)))
		for &lane, i in visibility {
			lane = f32((lit >> uint(i)) & 1)
		}
	}
	return visibility, visibility != {}
}

@(private = "file")
unload3 :: #force_inline proc(v: Vec8x3) -> (lanes: [8]vmath.Vec3) {
	x, y, z := simd.to_array(v.x), simd.to_array(v.y), simd.to_array(v.z)
	for lane in 0 ..< 8 {
		lanes[lane] = {x[lane], y[lane], z[lane]}
	}
	return lanes
}

// Prefiltered environment light times the split-sum specular response.
@(private = "file")
split_sum8 :: #force_inline proc(
	environment, f0: Vec8x3,
	dfg_x, dfg_y, scale: simd.f32x8,
) -> (
	specular: Vec8x3,
) {
	for c in 0 ..< 3 {
		specular[c] = environment[c] * (f0[c] * dfg_x + dfg_y) * scale
	}
	return specular
}

// Shades and stores one or two quads.
@(private)
store_pbr_quads :: proc(
	color: []u32,
	hdr: [][3]f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quads: []Shading_Quad,
) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	factors := &shader.material
	quad_textures: [2]Quad_Textures = ---
	visible: u32
	for quad, i in quads {
		uv, uv1 := &quad.samples.uv, &quad.samples.uv1
		quad_textures[i] = {
			uvs         = {
				{simd.to_array(uv.x), simd.to_array(uv.y)},
				{simd.to_array(uv1.x), simd.to_array(uv1.y)},
			},
			derivatives = quad.derivatives,
			mixed       = quad.mixed,
		}
		visible |= quad.visible << uint(4 * i)
	}

	textures := quad_textures[:len(quads)]
	// A single quad fills both halves; the second has no visible lanes.
	first, second := quads[0].samples, quads[len(quads) - 1].samples
	geometric := join3(first.normal, second.normal)
	position := join3(first.position, second.position)
	vertex_color := join4(first.color, second.color)
	tangent := join4(first.tangent, second.tangent)
	mapped := geometric
	if shader.normal_map != nil {
		texel := sample_slot8(
			textures,
			shader.normal_map,
			factors.normal_texcoord,
			&factors.normal_transform,
		)
		mapped = mapped_normal8(tangent, geometric, texel)
	}

	eye := splat3(shader.eye_position)
	// Zeroing it would cost every pixel; a layer's fields are set with its flag.
	lobe: Lobe8 = ---
	lobe.has_brushed, lobe.has_film = base.anisotropy != 0, base.iridescence != 0
	lobe.normal = normalize3(mapped)
	lobe.view = normalize3({eye.x - position.x, eye.y - position.y, eye.z - position.z})
	view_dot := dot8(lobe.normal, lobe.view)
	lobe.no_v = sat8(view_dot)
	lobe.has_retro = base.retroreflection != 0
	if lobe.has_retro {
		texel := sample_slot8(
			textures,
			shader.retroreflection_texture,
			factors.retroreflection_texcoord,
			&factors.retroreflection_transform,
		)

		lobe.retro = sat8(simd.f32x8(base.retroreflection) * texel.x)
		twice := simd.f32x8(2) * view_dot
		for c in 0 ..< 3 {
			lobe.mirrored[c] = lobe.normal[c] * twice - lobe.view[c]
		}
	}
	albedo := sample_slot8(
		textures,
		shader.texture,
		factors.base_texcoord,
		&factors.base_transform,
	)
	metal_rough := sample_slot8(
		textures,
		shader.metallic_roughness_texture,
		factors.mr_texcoord,
		&factors.mr_transform,
	)
	emissive := sample_slot8(
		textures,
		shader.emissive_texture,
		factors.emissive_texcoord,
		&factors.emissive_transform,
	)
	// Usually one image holds both.
	occlusion := metal_rough
	if shader.occlusion_texture != shader.metallic_roughness_texture ||
	   factors.occlusion_texcoord != factors.mr_texcoord ||
	   factors.occlusion_transform != factors.mr_transform {
		occlusion = sample_slot8(
			textures,
			shader.occlusion_texture,
			factors.occlusion_texcoord,
			&factors.occlusion_transform,
		)
	}
	// The strength is in the map's alpha channel.
	specular_factor := one
	if shader.specular_texture != nil {
		specular_factor = sample_alpha8(
			textures,
			shader.specular_texture,
			factors.specular_texcoord,
			&factors.specular_transform,
		)
	}
	specular_color := sample_slot8(
		textures,
		shader.specular_color_texture,
		factors.specular_color_texcoord,
		&factors.specular_color_transform,
	)

	alpha := one
	if base.alpha_mode != .Opaque {
		alpha = sample_alpha8(
			textures,
			shader.texture,
			factors.base_texcoord,
			&factors.base_transform,
		)
	}

	alpha *= simd.f32x8(base.alpha)
	metal := sat8(simd.f32x8(factors.metallic) * metal_rough.z)
	roughness := sat8(simd.f32x8(factors.perceptual_roughness) * metal_rough.y)
	dielectric := one - metal
	d0 := simd.f32x8(pbr.dielectric_f0(base^))
	strength := sat8(simd.f32x8(base.specular_factor) * specular_factor)

	// A colour above 1 raises the reflectance, which stops at all of the light.
	limit := simd.f32x8(1 / pbr.dielectric_f0(base^))
	base_color: Vec8x3
	for c in 0 ..< 3 {
		base_color[c] = sat8(simd.f32x8(factors.base_color[c]) * albedo[c]) * vertex_color[c]
		emissive[c] *= simd.f32x8(base.emissive[c])
		colour := simd.f32x8(base.specular_color_factor[c]) * specular_color[c]
		tint := strength * simd.select(simd.lanes_lt(colour, limit), colour, limit)
		lobe.diffuse[c] = base_color[c] * dielectric
		lobe.f0[c] = d0 * dielectric * tint + base_color[c] * metal
	}
	if base.unlit {
		store8(color, hdr, width, base, quads, base_color, alpha, visible)
		return
	}

	lobe.alpha2 = roughness_alpha2(roughness)
	if lobe.has_brushed {
		stretch := simd.f32x8(base.anisotropy)
		cosine := simd.f32x8(math.cos(factors.anisotropy_rotation))
		sine := simd.f32x8(math.sin(factors.anisotropy_rotation))
		direction := [2]simd.f32x8{cosine, sine}
		if shader.anisotropy_texture != nil {
			texel := sample_slot8(
				textures,
				shader.anisotropy_texture,
				factors.anisotropy_texcoord,
				&factors.anisotropy_transform,
			)

			stretch = sat8(stretch * texel.z)
			x, y := texel.x * simd.f32x8(2) - one, texel.y * simd.f32x8(2) - one
			squared := x * x + y * y
			inverse := one / simd.sqrt(squared)
			x, y = x * inverse, y * inverse
			set := simd.lanes_gt(squared, zero)
			direction.x = simd.select(set, cosine * x - sine * y, direction.x)
			direction.y = simd.select(set, sine * x + cosine * y, direction.y)
		}
		brushed_init8(&lobe.brushed, &lobe, tangent, direction, stretch, roughness)
	}
	if lobe.has_film {
		film := &lobe.film
		film.ior = base.iridescence_ior if base.iridescence_ior >= 1 else 1.3
		film.strength = simd.f32x8(base.iridescence)
		if shader.iridescence_texture != nil {
			texel := sample_slot8(
				textures,
				shader.iridescence_texture,
				factors.iridescence_texcoord,
				&factors.iridescence_transform,
			)
			film.strength = sat8(film.strength * texel.x)
		}

		// A zero thickness means unset.
		thickest := base.iridescence_thickness_maximum
		unset := simd.f32x8(thickest if thickest != 0 else 400)
		film.thickness = unset
		if shader.iridescence_thickness_texture != nil {
			texel := sample_slot8(
				textures,
				shader.iridescence_thickness_texture,
				factors.iridescence_thickness_texcoord,
				&factors.iridescence_thickness_transform,
			)

			thinnest := simd.f32x8(base.iridescence_thickness_minimum)
			thickness := thinnest + (simd.f32x8(thickest) - thinnest) * texel.y
			film.thickness = simd.select(simd.lanes_ne(thickness, zero), thickness, unset)
		}
	}

	transmission, kept_diffuse: simd.f32x8
	transmits := base.transmission != 0 && shader.transmission_texture != nil
	if transmits {
		transmission = simd.f32x8(base.transmission)
		if shader.transmission_factor_texture != nil {
			texel := sample_slot8(
				textures,
				shader.transmission_factor_texture,
				factors.transmission_texcoord,
				&factors.transmission_transform,
			)
			transmission = sat8(transmission * texel.x)
		}

		// Light that passes through a surface is not scattered back by it.
		kept_diffuse = one - transmission
		for c in 0 ..< 3 {
			lobe.diffuse[c] *= kept_diffuse
		}
	}

	coat_roughness: simd.f32x8
	lobe.has_coat = base.clearcoat != 0
	if lobe.has_coat {
		coat := sample_slot8(
			textures,
			shader.clearcoat_texture,
			factors.clearcoat_texcoord,
			&factors.clearcoat_transform,
		)
		rough := sample_slot8(
			textures,
			shader.clearcoat_roughness_texture,
			factors.coat_rough_texcoord,
			&factors.coat_rough_transform,
		)

		lobe.coat = sat8(simd.f32x8(base.clearcoat) * coat.z)
		coat_roughness = sat8(simd.f32x8(base.clearcoat_roughness) * rough.y)
		lobe.coat_alpha2 = roughness_alpha2(coat_roughness)
	}

	sheen: Vec8x3
	ambient_scaling: simd.f32x8
	lobe.has_sheen = base.sheen_color_factor != {}
	if lobe.has_sheen {
		sheen = sample_slot8(
			textures,
			shader.sheen_color_texture,
			factors.sheen_color_texcoord,
			&factors.sheen_color_transform,
		)
		for c in 0 ..< 3 {
			sheen[c] *= simd.f32x8(base.sheen_color_factor[c])
		}

		rough := one
		if shader.sheen_roughness_texture != nil {
			rough = sample_alpha8(
				textures,
				shader.sheen_roughness_texture,
				factors.sheen_roughness_texcoord,
				&factors.sheen_roughness_transform,
			)
		}

		rough = sat8(simd.f32x8(base.sheen_roughness_factor) * rough)
		lobe.sheen_rough = simd.to_array(rough)
		strongest := max3(sheen)
		lobe.sheened = simd.lanes_gt(strongest, zero)
		lobe.sheen = {sat8(sheen.x), sat8(sheen.y), sat8(sheen.z)}
		lobe.sheen_max = max3(lobe.sheen)
		lobe.sheen_energy_v = sheen_energy8(lobe.no_v, rough)
		ambient_scaling = simd.select(
			lobe.sheened,
			sat8(one - strongest * lobe.sheen_energy_v),
			one,
		)
	}

	direct: Vec8x3
	visibility, any_lit := sun_visibility8(
		shader,
		join4(first.light, second.light),
		geometric,
		lobe.normal,
		visible,
	)
	if any_lit {
		direct = direct8(
			&lobe,
			splat3(shader.sun_direction),
			splat3(shader.sun_radiance),
			simd.from_array(visibility),
			shader.sun_gloss,
		)
	}
	for i in 0 ..< shader.punctual_count {
		light := &shader.punctual[i]
		added: Vec8x3
		switch light.kind {
		case .Directional:
			added = direct8(&lobe, splat3(-light.direction), splat3(light.radiance), one)
		case .Point, .Spot:
			added = local_light8(&lobe, position, light)
		}
		for c in 0 ..< 3 {
			direct[c] += added[c]
		}
	}

	irradiance := splat3({shader.ambient, shader.ambient, shader.ambient})
	specular, coat_light: Vec8x3
	if ibl := shader.environment; ibl != nil {
		n, v := lobe.normal, lobe.view
		map_x, map_z := environments.into_map(ibl.turn, n.x, n.z)
		normal_u, normal_v := wide.octahedral_encode(map_x, n.y, map_z)
		irradiance = environments.sample_base8(&ibl.irradiance, normal_u, normal_v)
		if factors.env_specular_scale != 0 {
			scale := simd.f32x8(factors.env_specular_scale)
			top := simd.f32x8(f32(len(ibl.specular.levels) - 1))
			x, y, z := wide.reflection(n.x, n.y, n.z, v.x, v.y, v.z, view_dot)
			share: simd.f32x8
			if shader.openness != nil {
				share = open_share8(shader.openness, position, geometric, {x, y, z})
			}

			x, z = environments.into_map(ibl.turn, x, z)
			mirror_u, mirror_v := wide.octahedral_encode(x, y, z)
			environment := environments.sample8(&ibl.specular, mirror_u, mirror_v, roughness * top)
			if shader.openness != nil {
				for c in 0 ..< 3 {
					environment[c] = blocked(environment[c], irradiance[c], share)
				}
			}
			if lobe.has_retro {
				// Mirrored about the normal and reflected again, the view looks back
				// at itself.
				back_x, back_z := environments.into_map(ibl.turn, v.x, v.z)
				back_u, back_v := wide.octahedral_encode(back_x, v.y, back_z)
				back := environments.sample8(&ibl.specular, back_u, back_v, roughness * top)
				if shader.openness != nil {
					back_share := open_share8(shader.openness, position, geometric, v)
					for c in 0 ..< 3 {
						back[c] = blocked(back[c], irradiance[c], back_share)
					}
				}

				retroreflects := simd.lanes_gt(lobe.retro, zero)
				for c in 0 ..< 3 {
					mixed := environment[c] + (back[c] - environment[c]) * lobe.retro
					environment[c] = simd.select(retroreflects, mixed, environment[c])
				}
			}

			dfg_x, dfg_y := wide.brdf_dfg(view_dot, roughness)
			ambient_scale := scale * ambient_scaling if lobe.has_sheen else scale
			specular = split_sum8(environment, lobe.f0, dfg_x, dfg_y, ambient_scale)
			if lobe.has_coat {
				environment = environments.sample8(
					&ibl.specular,
					mirror_u,
					mirror_v,
					coat_roughness * top,
				)
				if shader.openness != nil {
					for c in 0 ..< 3 {
						environment[c] = blocked(environment[c], irradiance[c], share)
					}
				}

				dfg_x, dfg_y = wide.brdf_dfg(view_dot, coat_roughness)
				coat_f0 := splat3({0.04, 0.04, 0.04})
				coat_light = split_sum8(environment, coat_f0, dfg_x, dfg_y, scale)
				for c in 0 ..< 3 {
					coat_light[c] *= lobe.coat
				}
			}
		}
	}

	transmitted: Vec8x3
	through: Mask8
	if transmits {
		thickness := simd.f32x8(base.thickness)
		if shader.thickness_texture != nil {
			texel := sample_slot8(
				textures,
				shader.thickness_texture,
				factors.thickness_texcoord,
				&factors.thickness_transform,
			)
			thickness *= texel.y
		}
		transmitted, through = transmitted8(
			shader,
			base,
			&lobe,
			position,
			base_color,
			transmission,
			thickness,
			roughness,
			visible,
		)
	}

	ambient_occlusion := sat8(one + (occlusion.x - one) * simd.f32x8(base.occlusion_strength))
	result: Vec8x3
	for c in 0 ..< 3 {
		diffuse := base_color[c] * (irradiance[c] * dielectric) * ambient_occlusion
		if lobe.has_sheen {
			layered :=
				(base_color[c] * dielectric * ambient_scaling + sheen[c] * lobe.sheen_energy_v) *
				irradiance[c] *
				ambient_occlusion
			diffuse = simd.select(lobe.sheened, layered, diffuse)
		}
		if transmits {
			diffuse = simd.select(through, diffuse * kept_diffuse, diffuse)
		}

		result[c] =
			direct[c] + diffuse + specular[c] * ambient_occlusion + coat_light[c] + emissive[c]
		if transmits {
			result[c] += transmitted[c]
		}
	}
	store8(color, hdr, width, base, quads, result, alpha, visible)
}

// Writes the visible lanes that pass the alpha test.
@(private = "file")
store8 :: #force_inline proc(
	color: []u32,
	hdr: [][3]f32,
	width: int,
	base: ^pbr.Material,
	quads: []Shading_Quad,
	result: Vec8x3,
	alpha: simd.f32x8,
	visible: u32,
) {
	if hdr != nil && base.alpha_mode == .Opaque && visible == 0xFF {
		store_hdr_quads8(hdr, width, quads, result)
		return
	}

	shaded, alphas := unload3(result), simd.to_array(alpha)
	for quad, i in quads {
		for lane in 0 ..< 4 {
			index := 4 * i + lane
			if quad.visible & (1 << uint(lane)) == 0 ||
			   base.alpha_mode == .Mask && alphas[index] < base.alpha_cutoff {
				continue
			}

			pixel := (quad.y + (lane >> 1)) * width + quad.x + (lane & 1)
			if quad.depth != nil {
				quad.depth[pixel] = quad.z[lane]
			}
			store_pbr_pixel(color, hdr, pixel, base.alpha_mode, shaded[index], alphas[index])
		}
	}
}
