package gltf

import "core:encoding/json"
import "src:asset"
import "src:logs"
import materials "src:material"
import "src:vmath"

@(private)
decode_ext_clearcoat :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if coat_value, has_coat := field(extensions, "KHR_materials_clearcoat"); has_coat {
		coat, coat_ok := as_object(coat_value)
		if !coat_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_clearcoat is %s, it must be an object",
				kind_name(coat_value),
			)
		}

		coat_factor, coat_err := factor_number(coat, "clearcoatFactor", 0)
		if coat_err != .None {
			materials.destroy(material)
			return coat_err
		}

		if coat_factor < 0 || coat_factor > 1 {
			logs.debug(.Gltf, "clearcoatFactor is %v, clamped to 0 to 1", coat_factor)
		}
		material.factors.clearcoat = vmath.saturate(f32(coat_factor))
		coat_rough, coat_rough_err := factor_number(coat, "clearcoatRoughnessFactor", 0)
		if coat_rough_err != .None {
			materials.destroy(material)
			return coat_rough_err
		}

		if coat_rough < 0 || coat_rough > 1 {
			logs.debug(.Gltf, "clearcoatRoughnessFactor is %v, clamped to 0 to 1", coat_rough)
		}
		material.factors.clearcoat_roughness = vmath.saturate(f32(coat_rough))
		if err := decode_texture_slot(
			doc,
			material,
			coat,
			"clearcoatTexture",
			.Encoded_Bytes,
			{
				&material.clearcoat_texture,
				&material.has_clearcoat_texture,
				&material.factors.clearcoat_texcoord,
				&material.factors.clearcoat_transform,
			},
		); err != .None {
			return err
		}
		if err := decode_texture_slot(
			doc,
			material,
			coat,
			"clearcoatRoughnessTexture",
			.Encoded_Bytes,
			{
				&material.clearcoat_roughness_texture,
				&material.has_clearcoat_roughness_texture,
				&material.factors.coat_rough_texcoord,
				&material.factors.coat_rough_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_specular :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if spec_value, has_spec := field(extensions, "KHR_materials_specular"); has_spec {
		spec, spec_ok := as_object(spec_value)
		if !spec_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_specular is %s, it must be an object",
				kind_name(spec_value),
			)
		}

		spec_factor, spec_factor_err := factor_number(spec, "specularFactor", 1)
		if spec_factor_err != .None {
			materials.destroy(material)
			return spec_factor_err
		}

		if spec_factor < 0 || spec_factor > 1 {
			logs.debug(.Gltf, "specularFactor is %v, clamped to 0 to 1", spec_factor)
		}
		material.factors.specular_factor = vmath.saturate(f32(spec_factor))
		if color_value, has_color := field(spec, "specularColorFactor"); has_color {
			color_factor, color_ok := as_array(color_value)
			if !color_ok || len(color_factor) != 3 {
				materials.destroy(material)
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"specularColorFactor is %s with %d entries, it must be an array of 3 numbers",
					kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := float(color_factor[index])
				if !num_ok {
					materials.destroy(material)
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"specularColorFactor: entry %d is %s, it must be a number",
						index,
						kind_name(color_factor[index]),
					)
				}
				// Above 1 is allowed: the reflectance it gives is what stops at 1.
				if number < 0 {
					logs.debug(
						.Gltf,
						"specularColorFactor entry %d is %v, raised to 0",
						index,
						number,
					)
				}
				channels[index] = number
			}
			material.factors.specular_color_factor = {
				max(f32(channels[0]), 0),
				max(f32(channels[1]), 0),
				max(f32(channels[2]), 0),
			}
		}
		if err := decode_texture_slot(
			doc,
			material,
			spec,
			"specularTexture",
			.Encoded_Bytes,
			{
				&material.specular_texture,
				&material.has_specular_texture,
				&material.factors.specular_texcoord,
				&material.factors.specular_transform,
			},
		); err != .None {
			return err
		}
		if err := decode_texture_slot(
			doc,
			material,
			spec,
			"specularColorTexture",
			.Srgb,
			{
				&material.specular_color_texture,
				&material.has_specular_color_texture,
				&material.factors.specular_color_texcoord,
				&material.factors.specular_color_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_retroreflection :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if value, present := field(extensions, "KHR_materials_retroreflection"); present {
		retro, retro_ok := as_object(value)
		if !retro_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_retroreflection is %s, it must be an object",
				kind_name(value),
			)
		}

		factor, factor_err := factor_number(retro, "retroreflectionFactor", 0)
		if factor_err != .None {
			materials.destroy(material)
			return factor_err
		}
		if factor < 0 || factor > 1 {
			logs.debug(.Gltf, "retroreflectionFactor is %v, clamped to 0 to 1", factor)
		}

		material.factors.retroreflection = vmath.saturate(f32(factor))
		if err := decode_texture_slot(
			doc,
			material,
			retro,
			"retroreflectionTexture",
			.Encoded_Bytes,
			{
				&material.retroreflection_texture,
				&material.has_retroreflection_texture,
				&material.factors.retroreflection_texcoord,
				&material.factors.retroreflection_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_sheen :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if sheen_value, has_sheen := field(extensions, "KHR_materials_sheen"); has_sheen {
		sheen, sheen_ok := as_object(sheen_value)
		if !sheen_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_sheen is %s, it must be an object",
				kind_name(sheen_value),
			)
		}
		if color_value, has_color := field(sheen, "sheenColorFactor"); has_color {
			color_factor, color_ok := as_array(color_value)
			if !color_ok || len(color_factor) != 3 {
				materials.destroy(material)
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"sheenColorFactor is %s with %d entries, it must be an array of 3 numbers",
					kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := float(color_factor[index])
				if !num_ok {
					materials.destroy(material)
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"sheenColorFactor: entry %d is %s, it must be a number",
						index,
						kind_name(color_factor[index]),
					)
				}
				if number < 0 || number > 1 {
					logs.debug(
						.Gltf,
						"sheenColorFactor entry %d is %v, clamped to 0 to 1",
						index,
						number,
					)
				}
				channels[index] = number
			}
			material.factors.sheen_color_factor = {
				vmath.saturate(f32(channels[0])),
				vmath.saturate(f32(channels[1])),
				vmath.saturate(f32(channels[2])),
			}
		}

		sheen_rough, sheen_rough_err := factor_number(sheen, "sheenRoughnessFactor", 0)
		if sheen_rough_err != .None {
			materials.destroy(material)
			return sheen_rough_err
		}

		if sheen_rough < 0 || sheen_rough > 1 {
			logs.debug(.Gltf, "sheenRoughnessFactor is %v, clamped to 0 to 1", sheen_rough)
		}
		material.factors.sheen_roughness_factor = vmath.saturate(f32(sheen_rough))
		if err := decode_texture_slot(
			doc,
			material,
			sheen,
			"sheenColorTexture",
			.Srgb,
			{
				&material.sheen_color_texture,
				&material.has_sheen_color_texture,
				&material.factors.sheen_color_texcoord,
				&material.factors.sheen_color_transform,
			},
		); err != .None {
			return err
		}
		if err := decode_texture_slot(
			doc,
			material,
			sheen,
			"sheenRoughnessTexture",
			.Encoded_Bytes,
			{
				&material.sheen_roughness_texture,
				&material.has_sheen_roughness_texture,
				&material.factors.sheen_roughness_texcoord,
				&material.factors.sheen_roughness_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_anisotropy :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if aniso_value, has_aniso := field(extensions, "KHR_materials_anisotropy"); has_aniso {
		aniso, aniso_ok := as_object(aniso_value)
		if !aniso_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_anisotropy is %s, it must be an object",
				kind_name(aniso_value),
			)
		}

		strength, strength_err := factor_number(aniso, "anisotropyStrength", 0)
		if strength_err != .None {
			materials.destroy(material)
			return strength_err
		}

		if strength < 0 || strength > 1 {
			logs.debug(.Gltf, "anisotropyStrength is %v, clamped to 0 to 1", strength)
		}
		material.factors.anisotropy = vmath.saturate(f32(strength))
		rotation, rotation_err := factor_number(aniso, "anisotropyRotation", 0)
		if rotation_err != .None {
			materials.destroy(material)
			return rotation_err
		}

		material.factors.anisotropy_rotation = f32(rotation)
		if err := decode_texture_slot(
			doc,
			material,
			aniso,
			"anisotropyTexture",
			.Encoded_Bytes,
			{
				&material.anisotropy_texture,
				&material.has_anisotropy_texture,
				&material.factors.anisotropy_texcoord,
				&material.factors.anisotropy_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_iridescence :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if irid_value, has_irid := field(extensions, "KHR_materials_iridescence"); has_irid {
		irid, irid_ok := as_object(irid_value)
		if !irid_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_iridescence is %s, it must be an object",
				kind_name(irid_value),
			)
		}

		factor, factor_err := factor_number(irid, "iridescenceFactor", 0)
		if factor_err != .None {
			materials.destroy(material)
			return factor_err
		}

		if factor < 0 || factor > 1 {
			logs.debug(.Gltf, "iridescenceFactor is %v, clamped to 0 to 1", factor)
		}
		material.factors.iridescence = vmath.saturate(f32(factor))
		ior, ior_err := factor_number(irid, "iridescenceIor", 1.3)
		if ior_err != .None {
			materials.destroy(material)
			return ior_err
		}
		if ior < 1 || ior > 3 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceIor is %v, allowed is 1 to 3",
				ior,
			)
		}

		material.factors.iridescence_ior = f32(ior)
		thickness_min, tmin_err := factor_number(irid, "iridescenceThicknessMinimum", 100)
		if tmin_err != .None {
			materials.destroy(material)
			return tmin_err
		}
		if thickness_min < 0 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceThicknessMinimum is %v nm, allowed is 0 or more",
				thickness_min,
			)
		}

		material.factors.iridescence_thickness_minimum = f32(thickness_min)
		thickness_max, tmax_err := factor_number(irid, "iridescenceThicknessMaximum", 400)
		if tmax_err != .None {
			materials.destroy(material)
			return tmax_err
		}
		if thickness_max < 0 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceThicknessMaximum is %v nm, allowed is 0 or more",
				thickness_max,
			)
		}

		material.factors.iridescence_thickness_maximum = f32(thickness_max)
		if err := decode_texture_slot(
			doc,
			material,
			irid,
			"iridescenceTexture",
			.Encoded_Bytes,
			{
				&material.iridescence_texture,
				&material.has_iridescence_texture,
				&material.factors.iridescence_texcoord,
				&material.factors.iridescence_transform,
			},
		); err != .None {
			return err
		}
		if err := decode_texture_slot(
			doc,
			material,
			irid,
			"iridescenceThicknessTexture",
			.Encoded_Bytes,
			{
				&material.iridescence_thickness_texture,
				&material.has_iridescence_thickness_texture,
				&material.factors.iridescence_thickness_texcoord,
				&material.factors.iridescence_thickness_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_transmission :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if trans_value, has_trans := field(extensions, "KHR_materials_transmission"); has_trans {
		trans, trans_ok := as_object(trans_value)
		if !trans_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_transmission is %s, it must be an object",
				kind_name(trans_value),
			)
		}

		trans_factor, trans_factor_err := factor_number(trans, "transmissionFactor", 0)
		if trans_factor_err != .None {
			materials.destroy(material)
			return trans_factor_err
		}

		if trans_factor < 0 || trans_factor > 1 {
			logs.debug(.Gltf, "transmissionFactor is %v, clamped to 0 to 1", trans_factor)
		}
		material.factors.transmission = vmath.saturate(f32(trans_factor))
		if err := decode_texture_slot(
			doc,
			material,
			trans,
			"transmissionTexture",
			.Encoded_Bytes,
			{
				&material.transmission_texture,
				&material.has_transmission_texture,
				&material.factors.transmission_texcoord,
				&material.factors.transmission_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_volume :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if vol_value, has_vol := field(extensions, "KHR_materials_volume"); has_vol {
		vol, vol_ok := as_object(vol_value)
		if !vol_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_volume is %s, it must be an object",
				kind_name(vol_value),
			)
		}

		material.factors.attenuation_color = {1, 1, 1}
		if color_value, has_color := field(vol, "attenuationColor"); has_color {
			color_factor, color_ok := as_array(color_value)
			if !color_ok || len(color_factor) != 3 {
				materials.destroy(material)
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"attenuationColor is %s with %d entries, it must be an array of 3 numbers",
					kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := float(color_factor[index])
				if !num_ok {
					materials.destroy(material)
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"attenuationColor: entry %d is %s, it must be a number",
						index,
						kind_name(color_factor[index]),
					)
				}
				if number < 0 || number > 1 {
					logs.debug(
						.Gltf,
						"attenuationColor entry %d is %v, clamped to 0 to 1",
						index,
						number,
					)
				}
				channels[index] = number
			}
			material.factors.attenuation_color = {
				vmath.saturate(f32(channels[0])),
				vmath.saturate(f32(channels[1])),
				vmath.saturate(f32(channels[2])),
			}
		}
		if dist_value, has_dist := field(vol, "attenuationDistance"); has_dist {
			dist_number, dist_ok := float(dist_value)
			if !dist_ok || dist_number <= 0 {
				materials.destroy(material)
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"attenuationDistance is %s (numeric value %v), it must be a number above 0",
					kind_name(dist_value),
					dist_number,
				)
			}
			material.factors.attenuation_distance = f32(dist_number)
		}

		thickness, thickness_err := factor_number(vol, "thicknessFactor", 0)
		if thickness_err != .None || thickness < 0 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"thicknessFactor is %v (read error: %v), it must be a number of 0 or more",
				thickness,
				thickness_err,
			)
		}

		material.factors.thickness = f32(thickness)
		if err := decode_texture_slot(
			doc,
			material,
			vol,
			"thicknessTexture",
			.Encoded_Bytes,
			{
				&material.thickness_texture,
				&material.has_thickness_texture,
				&material.factors.thickness_texcoord,
				&material.factors.thickness_transform,
			},
		); err != .None {
			return err
		}
	}
	return .None
}

@(private)
decode_ext_ior :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if ior_value, has_ior := field(extensions, "KHR_materials_ior"); has_ior {
		ior_obj, ior_ok := as_object(ior_value)
		if !ior_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_ior is %s, it must be an object",
				kind_name(ior_value),
			)
		}

		ior, ior_err := factor_number(ior_obj, "ior", 1.5)
		if ior_err != .None {
			materials.destroy(material)
			return ior_err
		}
		if ior < 1 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_ior: ior is %v, allowed is 1 or more",
				ior,
			)
		}
		material.factors.ior = f32(ior)
	}
	return .None
}

@(private)
decode_ext_emissive_strength :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if es_value, has_es := field(extensions, "KHR_materials_emissive_strength"); has_es {
		es_obj, es_ok := as_object(es_value)
		if !es_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_emissive_strength is %s, it must be an object",
				kind_name(es_value),
			)
		}

		strength, strength_err := factor_number(es_obj, "emissiveStrength", 1)
		if strength_err != .None {
			materials.destroy(material)
			return strength_err
		}
		if strength < 0 {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"emissiveStrength is %v, allowed is 0 or more",
				strength,
			)
		}

		s := f32(strength)
		e := material.factors.emissive
		material.factors.emissive = {e.x * s, e.y * s, e.z * s}
	}
	return .None
}

@(private)
decode_ext_unlit :: proc(
	doc: ^Doc,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if unlit_value, has_unlit := field(extensions, "KHR_materials_unlit"); has_unlit {
		if _, unlit_ok := as_object(unlit_value); !unlit_ok {
			materials.destroy(material)
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_unlit is %s, it must be an object",
				kind_name(unlit_value),
			)
		}
		material.factors.unlit = true
	}
	return .None
}
