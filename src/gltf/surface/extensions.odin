package surface

import "core:encoding/json"
import "src:asset"
import "src:gltf/document"
import "src:logs"
import materials "src:material"
import "src:vmath"

decode_ext_clearcoat :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if coat_value, has_coat := extensions["KHR_materials_clearcoat"]; has_coat {
		coat, coat_ok := (coat_value).(json.Object)
		if !coat_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_clearcoat is %s, it must be an object",
				document.kind_name(coat_value),
			)
		}

		coat_factor := document.factor_number(coat, "clearcoatFactor", 0) or_return

		if coat_factor < 0 || coat_factor > 1 {
			logs.debug(.Gltf, "clearcoatFactor is %v, clamped to 0 to 1", coat_factor)
		}
		material.factors.clearcoat = vmath.saturate(f32(coat_factor))
		coat_rough := document.factor_number(coat, "clearcoatRoughnessFactor", 0) or_return

		if coat_rough < 0 || coat_rough > 1 {
			logs.debug(.Gltf, "clearcoatRoughnessFactor is %v, clamped to 0 to 1", coat_rough)
		}
		material.factors.clearcoat_roughness = vmath.saturate(f32(coat_rough))
	}
	return .None
}

decode_ext_specular :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if spec_value, has_spec := extensions["KHR_materials_specular"]; has_spec {
		spec, spec_ok := (spec_value).(json.Object)
		if !spec_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_specular is %s, it must be an object",
				document.kind_name(spec_value),
			)
		}

		spec_factor := document.factor_number(spec, "specularFactor", 1) or_return

		if spec_factor < 0 || spec_factor > 1 {
			logs.debug(.Gltf, "specularFactor is %v, clamped to 0 to 1", spec_factor)
		}
		material.factors.specular_factor = vmath.saturate(f32(spec_factor))
		if color_value, has_color := spec["specularColorFactor"]; has_color {
			color_factor, color_ok := (color_value).(json.Array)
			if !color_ok || len(color_factor) != 3 {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"specularColorFactor is %s with %d entries, it must be an array of 3 numbers",
					document.kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := document.float(color_factor[index])
				if !num_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"specularColorFactor: entry %d is %s, it must be a number",
						index,
						document.kind_name(color_factor[index]),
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
	}
	return .None
}

decode_ext_retroreflection :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if value, present := extensions["KHR_materials_retroreflection"]; present {
		retro, retro_ok := (value).(json.Object)
		if !retro_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_retroreflection is %s, it must be an object",
				document.kind_name(value),
			)
		}

		factor := document.factor_number(retro, "retroreflectionFactor", 0) or_return
		if factor < 0 || factor > 1 {
			logs.debug(.Gltf, "retroreflectionFactor is %v, clamped to 0 to 1", factor)
		}

		material.factors.retroreflection = vmath.saturate(f32(factor))
	}
	return .None
}

decode_ext_sheen :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if sheen_value, has_sheen := extensions["KHR_materials_sheen"]; has_sheen {
		sheen, sheen_ok := (sheen_value).(json.Object)
		if !sheen_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_sheen is %s, it must be an object",
				document.kind_name(sheen_value),
			)
		}
		if color_value, has_color := sheen["sheenColorFactor"]; has_color {
			color_factor, color_ok := (color_value).(json.Array)
			if !color_ok || len(color_factor) != 3 {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"sheenColorFactor is %s with %d entries, it must be an array of 3 numbers",
					document.kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := document.float(color_factor[index])
				if !num_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"sheenColorFactor: entry %d is %s, it must be a number",
						index,
						document.kind_name(color_factor[index]),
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

		sheen_rough := document.factor_number(sheen, "sheenRoughnessFactor", 0) or_return

		if sheen_rough < 0 || sheen_rough > 1 {
			logs.debug(.Gltf, "sheenRoughnessFactor is %v, clamped to 0 to 1", sheen_rough)
		}
		material.factors.sheen_roughness_factor = vmath.saturate(f32(sheen_rough))
	}
	return .None
}

decode_ext_anisotropy :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if aniso_value, has_aniso := extensions["KHR_materials_anisotropy"]; has_aniso {
		aniso, aniso_ok := (aniso_value).(json.Object)
		if !aniso_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_anisotropy is %s, it must be an object",
				document.kind_name(aniso_value),
			)
		}

		strength := document.factor_number(aniso, "anisotropyStrength", 0) or_return

		if strength < 0 || strength > 1 {
			logs.debug(.Gltf, "anisotropyStrength is %v, clamped to 0 to 1", strength)
		}
		material.factors.anisotropy = vmath.saturate(f32(strength))
		rotation := document.factor_number(aniso, "anisotropyRotation", 0) or_return

		material.factors.anisotropy_rotation = f32(rotation)
	}
	return .None
}

decode_ext_iridescence :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if irid_value, has_irid := extensions["KHR_materials_iridescence"]; has_irid {
		irid, irid_ok := (irid_value).(json.Object)
		if !irid_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_iridescence is %s, it must be an object",
				document.kind_name(irid_value),
			)
		}

		factor := document.factor_number(irid, "iridescenceFactor", 0) or_return

		if factor < 0 || factor > 1 {
			logs.debug(.Gltf, "iridescenceFactor is %v, clamped to 0 to 1", factor)
		}
		material.factors.iridescence = vmath.saturate(f32(factor))
		ior := document.factor_number(irid, "iridescenceIor", 1.3) or_return
		if ior < 1 || ior > 3 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceIor is %v, allowed is 1 to 3",
				ior,
			)
		}

		material.factors.iridescence_ior = f32(ior)
		thickness_min := document.factor_number(irid, "iridescenceThicknessMinimum", 100) or_return
		if thickness_min < 0 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceThicknessMinimum is %v nm, allowed is 0 or more",
				thickness_min,
			)
		}

		material.factors.iridescence_thickness_minimum = f32(thickness_min)
		thickness_max := document.factor_number(irid, "iridescenceThicknessMaximum", 400) or_return
		if thickness_max < 0 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"iridescenceThicknessMaximum is %v nm, allowed is 0 or more",
				thickness_max,
			)
		}

		material.factors.iridescence_thickness_maximum = f32(thickness_max)
	}
	return .None
}

decode_ext_transmission :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if trans_value, has_trans := extensions["KHR_materials_transmission"]; has_trans {
		trans, trans_ok := (trans_value).(json.Object)
		if !trans_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_transmission is %s, it must be an object",
				document.kind_name(trans_value),
			)
		}

		trans_factor := document.factor_number(trans, "transmissionFactor", 0) or_return

		if trans_factor < 0 || trans_factor > 1 {
			logs.debug(.Gltf, "transmissionFactor is %v, clamped to 0 to 1", trans_factor)
		}
		material.factors.transmission = vmath.saturate(f32(trans_factor))
	}
	return .None
}

decode_ext_volume :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if vol_value, has_vol := extensions["KHR_materials_volume"]; has_vol {
		vol, vol_ok := (vol_value).(json.Object)
		if !vol_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_volume is %s, it must be an object",
				document.kind_name(vol_value),
			)
		}

		material.factors.attenuation_color = {1, 1, 1}
		if color_value, has_color := vol["attenuationColor"]; has_color {
			color_factor, color_ok := (color_value).(json.Array)
			if !color_ok || len(color_factor) != 3 {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"attenuationColor is %s with %d entries, it must be an array of 3 numbers",
					document.kind_name(color_value),
					len(color_factor),
				)
			}

			channels: [3]f64
			for index in 0 ..< 3 {
				number, num_ok := document.float(color_factor[index])
				if !num_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"attenuationColor: entry %d is %s, it must be a number",
						index,
						document.kind_name(color_factor[index]),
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
		if dist_value, has_dist := vol["attenuationDistance"]; has_dist {
			dist_number, dist_ok := document.float(dist_value)
			if !dist_ok || dist_number <= 0 {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"attenuationDistance is %s (numeric value %v), it must be a number above 0",
					document.kind_name(dist_value),
					dist_number,
				)
			}
			material.factors.attenuation_distance = f32(dist_number)
		}

		thickness, thickness_err := document.factor_number(vol, "thicknessFactor", 0)
		if thickness_err != .None || thickness < 0 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"thicknessFactor is %v (read error: %v), it must be a number of 0 or more",
				thickness,
				thickness_err,
			)
		}

		material.factors.thickness = f32(thickness)
	}
	return .None
}

decode_ext_ior :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if ior_value, has_ior := extensions["KHR_materials_ior"]; has_ior {
		ior_obj, ior_ok := (ior_value).(json.Object)
		if !ior_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_ior is %s, it must be an object",
				document.kind_name(ior_value),
			)
		}

		ior := document.factor_number(ior_obj, "ior", 1.5) or_return
		if ior < 1 {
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

decode_ext_emissive_strength :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if es_value, has_es := extensions["KHR_materials_emissive_strength"]; has_es {
		es_obj, es_ok := (es_value).(json.Object)
		if !es_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_emissive_strength is %s, it must be an object",
				document.kind_name(es_value),
			)
		}

		strength := document.factor_number(es_obj, "emissiveStrength", 1) or_return
		if strength < 0 {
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

decode_ext_unlit :: proc(
	doc: ^Source,
	extensions: json.Object,
	material: ^materials.Loaded,
) -> asset.Error {
	if unlit_value, has_unlit := extensions["KHR_materials_unlit"]; has_unlit {
		if _, unlit_ok := (unlit_value).(json.Object); !unlit_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"KHR_materials_unlit is %s, it must be an object",
				document.kind_name(unlit_value),
			)
		}
		material.factors.unlit = true
	}
	return .None
}
