package gltf

import "core:encoding/json"
import "src:asset"
import "src:logs"
import mats "src:material"
import "src:pbr"
import "src:texture"
import "src:vmath"

// Texture-info extras in one parse: the texCoord (the extension's
// texCoord wins) and the optional KHR_texture_transform, coordinate first.
@(private = "file")
texture_info_extras :: proc(
	info: json.Object,
) -> (
	coord: int,
	transform: pbr.Uv_Transform,
	present: bool,
	err: asset.Error,
) {
	coord_found := false
	tf: json.Object
	has_tf := false
	if ext_value, has_ext := field(info, "extensions"); has_ext {
		extensions, ext_ok := as_object(ext_value)
		if !ext_ok {
			return 0, {}, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"texture info: extensions is %s, it must be an object",
				kind_name(ext_value),
			)
		}
		if tf_value, present_tf := field(extensions, "KHR_texture_transform"); present_tf {
			tf_obj, tf_ok := as_object(tf_value)
			if !tf_ok {
				return 0, {}, false, asset.fail(
					.Gltf,
					.MalformedGltf,
					"texture info: KHR_texture_transform is %s, it must be an object",
					kind_name(tf_value),
				)
			}
			tf = tf_obj
			has_tf = true
			if coord_value, coord_present := field(tf, "texCoord"); coord_present {
				parsed, coord_ok := gltf_int(coord_value)
				if !coord_ok {
					return 0, {}, false, asset.fail(
						.Gltf,
						.MalformedGltf,
						"KHR_texture_transform: texCoord is %s (numeric value %v), it must be a whole number",
						kind_name(coord_value),
						float(coord_value) or_else 0,
					)
				}
				if parsed < 0 {
					return 0, {}, false, asset.fail(
						.Gltf,
						.MalformedGltf,
						"KHR_texture_transform: texCoord is %d, allowed is 0 or more",
						parsed,
					)
				}
				coord = parsed
				coord_found = true
			}
		}
	}
	if !coord_found {
		coord_err: asset.Error
		coord, coord_err = int_field(info, "texCoord", 0)
		if coord_err != .None {
			return 0, {}, false, coord_err
		}
		if coord < 0 {
			return 0, {}, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"texture info: texCoord is %d, allowed is 0 or more",
				coord,
			)
		}
	}
	if !has_tf {
		return coord, {}, false, .None
	}

	offset: [2]f64 = {0, 0}
	if _, off_err := numbers(tf, "offset", offset[:]); off_err != .None {
		return 0, {}, false, off_err
	}

	scale: [2]f64 = {1, 1}
	if _, scale_err := numbers(tf, "scale", scale[:]); scale_err != .None {
		return 0, {}, false, scale_err
	}

	rotation, rot_err := factor_number(tf, "rotation", 0)
	if rot_err != .None {
		return 0, {}, false, rot_err
	}
	transform = {
		offset = {f32(offset[0]), f32(offset[1])},
		rotation = f32(rotation),
		scale = {f32(scale[0]), f32(scale[1])},
	}
	return coord, transform, true, .None
}

@(private)
factor_number :: proc(obj: json.Object, key: string, fallback: f64) -> (f64, asset.Error) {
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	number, ok := float(value)
	if !ok {
		return 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"field %q is %s, it must be a number",
			key,
			kind_name(value),
		)
	}
	return number, .None
}

// Shared texture-info decode for every material texture slot: object
// assert, texture load, texcoord, and optional KHR_texture_transform.
// On error the loaded texture (if any) is destroyed here.
@(private)
decode_material_texture :: proc(
	doc: ^Doc,
	info_value: json.Value,
	color_space: texture.Color_Space,
) -> (
	tex: texture.Texture,
	coord: int,
	transform: pbr.Uv_Transform,
	transform_present: bool,
	err: asset.Error,
) {
	info, info_ok := as_object(info_value)
	if !info_ok {
		return {}, 0, {}, false, asset.fail(.Gltf, .MalformedGltf, "texture info is %s, it must be an object", kind_name(info_value))
	}

	tex, err = load_texture(doc, info, color_space)
	if err != .None {
		return {}, 0, {}, false, err
	}

	coord, transform, transform_present, err = texture_info_extras(info)
	if err != .None {
		texture.destroy(&tex)
		return {}, 0, {}, false, err
	}
	return tex, coord, transform, transform_present, .None
}

@(private)
decode_pbr_factors :: proc(mat_obj: json.Object, material: ^mats.Loaded) -> asset.Error {
	pbr_value, has_pbr := field(mat_obj, "pbrMetallicRoughness")
	if !has_pbr {
		return .None
	}

	pbr_obj, pbr_ok := as_object(pbr_value)
	if !pbr_ok {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"pbrMetallicRoughness is %s, it must be an object",
			kind_name(pbr_value),
		)
	}
	if factor_value, present := field(pbr_obj, "baseColorFactor"); present {
		factor, factor_ok := as_array(factor_value)
		if !factor_ok || len(factor) > 4 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"baseColorFactor is %s with %d entries, it must be an array of at most 4 numbers",
				kind_name(factor_value),
				len(factor),
			)
		}

		channels: [3]f64 = {1, 1, 1}
		for index in 0 ..< min(len(factor), 3) {
			number, num_ok := float(factor[index])
			if !num_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"baseColorFactor: entry %d is %s, it must be a number",
					index,
					kind_name(factor[index]),
				)
			}
			if number < 0 || number > 1 {
				logs.debug(
					.Gltf,
					"baseColorFactor entry %d is %v, clamped to 0 to 1",
					index,
					number,
				)
			}
			channels[index] = number
		}
		material.factors.base_color = {
			vmath.saturate(f32(channels[0])),
			vmath.saturate(f32(channels[1])),
			vmath.saturate(f32(channels[2])),
		}
		if len(factor) == 4 {
			alpha_num, alpha_ok := float(factor[3])
			if !alpha_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"baseColorFactor: entry 3 (alpha) is %s, it must be a number",
					kind_name(factor[3]),
				)
			}
			if alpha_num < 0 || alpha_num > 1 {
				logs.debug(.Gltf, "baseColorFactor alpha is %v, clamped to 0 to 1", alpha_num)
			}
			material.factors.alpha = vmath.saturate(f32(alpha_num))
		}
	}

	metallic, metallic_err := unit_factor(pbr_obj, "metallicFactor", 1)
	if metallic_err != .None {
		return metallic_err
	}

	material.factors.metallic = metallic
	roughness, roughness_err := unit_factor(pbr_obj, "roughnessFactor", 1)
	if roughness_err != .None {
		return roughness_err
	}

	material.factors.perceptual_roughness = roughness
	return .None
}

// Whether the occlusion map is the metallic-roughness map: the same image, read
// the same way. Exporters usually pack both into one.
@(private)
occlusion_is_packed :: proc(doc: ^Doc, material: json.Object) -> bool {
	pbr_value := field(material, "pbrMetallicRoughness") or_return
	core := as_object(pbr_value) or_return
	sources, samplers: [2]int
	for value, i in ([2]json.Value{field(material, "occlusionTexture") or_return, field(core, "metallicRoughnessTexture") or_return}) {
		info := as_object(value) or_return
		index, index_err := int_field(info, "index", -1)
		textures, textures_err := array_field(doc.root, "textures")
		if index_err != .None || index < 0 || textures_err != .None {
			return false
		}

		entry, entry_err := object_at(textures, index)
		if entry_err != .None {
			return false
		}

		source_err, sampler_err: asset.Error
		sources[i], source_err = texture_source_index(entry)
		samplers[i], sampler_err = int_field(entry, "sampler", -1)
		if source_err != .None || sampler_err != .None {
			return false
		}
	}
	return sources[0] == sources[1] && samplers[0] == samplers[1]
}


// Where a texture slot lives in the material object. The colour space of
// each slot comes from the material package's slot_space table.
@(private)
Slot_Parent :: enum u8 {
	Material,
	Pbr,
	Clearcoat,
	Specular,
	Sheen,
	Retroreflection,
	Anisotropy,
	Iridescence,
	Transmission,
	Volume,
}

@(private, rodata)
PARENT_KEYS := [Slot_Parent]string {
	.Material        = "",
	.Pbr             = "pbrMetallicRoughness",
	.Clearcoat       = "KHR_materials_clearcoat",
	.Specular        = "KHR_materials_specular",
	.Sheen           = "KHR_materials_sheen",
	.Retroreflection = "KHR_materials_retroreflection",
	.Anisotropy      = "KHR_materials_anisotropy",
	.Iridescence     = "KHR_materials_iridescence",
	.Transmission    = "KHR_materials_transmission",
	.Volume          = "KHR_materials_volume",
}

@(private)
Slot_Source :: struct {
	parent: Slot_Parent,
	key:    string,
}

@(private, rodata)
SLOT_SOURCES := [pbr.Texture_Slot]Slot_Source {
	.Base_Color            = {.Pbr, "baseColorTexture"},
	.Metallic_Roughness    = {.Pbr, "metallicRoughnessTexture"},
	.Normal                = {.Material, "normalTexture"},
	.Emissive              = {.Material, "emissiveTexture"},
	.Occlusion             = {.Material, "occlusionTexture"},
	.Clearcoat             = {.Clearcoat, "clearcoatTexture"},
	.Clearcoat_Roughness   = {.Clearcoat, "clearcoatRoughnessTexture"},
	.Specular              = {.Specular, "specularTexture"},
	.Specular_Color        = {.Specular, "specularColorTexture"},
	.Retroreflection       = {.Retroreflection, "retroreflectionTexture"},
	.Sheen_Color           = {.Sheen, "sheenColorTexture"},
	.Sheen_Roughness       = {.Sheen, "sheenRoughnessTexture"},
	.Anisotropy            = {.Anisotropy, "anisotropyTexture"},
	.Iridescence           = {.Iridescence, "iridescenceTexture"},
	.Iridescence_Thickness = {.Iridescence, "iridescenceThicknessTexture"},
	.Thickness             = {.Volume, "thicknessTexture"},
	.Transmission          = {.Transmission, "transmissionTexture"},
}

// The object holding slots of one parent kind, if the material has it.
@(private)
resolve_slot_parent :: proc(
	mat_obj: json.Object,
	extensions: json.Object,
	has_extensions: bool,
	kind: Slot_Parent,
) -> (
	parent: json.Object,
	present: bool,
	err: asset.Error,
) {
	switch kind {
	case .Material:
		return mat_obj, true, .None
	case .Pbr:
		value, has_value := field(mat_obj, "pbrMetallicRoughness")
		if !has_value {
			return {}, false, .None
		}
		obj, obj_ok := as_object(value)
		if !obj_ok {
			return {}, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"pbrMetallicRoughness is %s, it must be an object",
				kind_name(value),
			)
		}
		return obj, true, .None
	case .Clearcoat, .Specular, .Sheen, .Retroreflection, .Anisotropy, .Iridescence, .Transmission, .Volume:
		if !has_extensions {
			return {}, false, .None
		}
		key := PARENT_KEYS[kind]
		value, has_value := field(extensions, key)
		if !has_value {
			return {}, false, .None
		}
		obj, obj_ok := as_object(value)
		if !obj_ok {
			return {}, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"%s is %s, it must be an object",
				key,
				kind_name(value),
			)
		}
		return obj, true, .None
	}
	return {}, false, .None
}

// Decodes one texture slot from its parent object into the material.
@(private)
decode_slot_texture :: proc(
	doc: ^Doc,
	material: ^mats.Loaded,
	parent: json.Object,
	key: string,
	slot: pbr.Texture_Slot,
) -> asset.Error {
	info_value, present := field(parent, key)
	if !present {
		return .None
	}

	tex, coord, tf, tf_present, err := decode_material_texture(doc, info_value, mats.slot_space[slot])
	if err != .None {
		logs.debug(.Gltf, "in texture slot %q", key)
		return err
	}

	material.textures[slot] = tex
	material.present += {slot}
	material.factors.texcoords[slot] = coord
	if tf_present {
		material.factors.transforms[slot] = tf
	}
	return .None
}

// On failure the partial material is destroyed here, once.
decode_material :: proc(
	doc: ^Doc,
	material_index: int,
) -> (
	material: mats.Loaded,
	err: asset.Error,
) {
	material, err = decode_material_into(doc, material_index)
	if err != .None {
		logs.debug(.Gltf, "in material %d", material_index)
		mats.destroy(&material)
		return {}, err
	}
	return material, .None
}

@(private)
decode_material_into :: proc(
	doc: ^Doc,
	material_index: int,
) -> (
	material: mats.Loaded,
	err: asset.Error,
) {
	material.factors = pbr.material_default()
	if material_index < 0 {
		return material, .None
	}

	materials_arr, materials_err := array_field(doc.root, "materials")
	if materials_err != .None {
		return material, materials_err
	}

	mat_obj, mat_obj_err := object_at(materials_arr, material_index)
	if mat_obj_err != .None {
		return material, mat_obj_err
	}
	if factor_value, present := field(mat_obj, "emissiveFactor"); present {
		factor, factor_ok := as_array(factor_value)
		if !factor_ok || len(factor) > 3 {
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: emissiveFactor is %s with %d entries, it must be an array of at most 3 numbers", material_index, kind_name(factor_value), len(factor))
		}

		channels: [3]f64
		for index in 0 ..< len(factor) {
			number, num_ok := float(factor[index])
			if !num_ok {
				return material, asset.fail(.Gltf, .MalformedGltf, "material %d: emissiveFactor entry %d is %s, it must be a number", material_index, index, kind_name(factor[index]))
			}
			channels[index] = number
		}
		// No saturate: emissiveFactor minimum is 0 with no maximum (HDR).
		material.factors.emissive = {f32(channels[0]), f32(channels[1]), f32(channels[2])}
	}
	if info_value, present := field(mat_obj, "occlusionTexture"); present {
		info, info_ok := as_object(info_value)
		if !info_ok {
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: occlusionTexture is %s, it must be an object", material_index, kind_name(info_value))
		}

		strength, strength_err := factor_number(info, "strength", 1)
		if strength_err != .None {
			return material, strength_err
		}
		if strength < 0 || strength > 1 {
			logs.debug(
				.Gltf,
				"material %d: occlusion strength is %v, clamped to 0 to 1",
				material_index,
				strength,
			)
		}

		material.factors.occlusion_strength = vmath.saturate(f32(strength))
		if occlusion_is_packed(doc, mat_obj) {
			// decode_pbr_factors loads the image through the texture loop;
			// only how to look it up is read here.
			coord, transform, _, extras_err := texture_info_extras(info)
			if extras_err != .None {
				logs.debug(.Gltf, "in texture slot \"occlusionTexture\"")
				return material, extras_err
			}

			material.occlusion_in_metallic_roughness = true
			material.factors.texcoords[.Occlusion] = coord
			material.factors.transforms[.Occlusion] = transform
		} else if slot_err := decode_slot_texture(doc, &material, mat_obj, "occlusionTexture", .Occlusion); slot_err != .None {
			return material, slot_err
		}
	}
	if ds_value, present := field(mat_obj, "doubleSided"); present {
		ds, ds_ok := ds_value.(json.Boolean)
		if !ds_ok {
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: doubleSided is %s, it must be a boolean", material_index, kind_name(ds_value))
		}
		material.factors.double_sided = bool(ds)
	}
	if mode_value, present := field(mat_obj, "alphaMode"); present {
		mode_name, mode_ok := mode_value.(json.String)
		if !mode_ok {
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: alphaMode is %s, it must be a string", material_index, kind_name(mode_value))
		}
		switch mode_name {
		case "OPAQUE":
		case "MASK":
			material.factors.alpha_mode = .Mask
		case "BLEND":
			material.factors.alpha_mode = .Blend
		case:
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: alphaMode is %q, allowed are OPAQUE, MASK and BLEND", material_index, mode_name)
		}
	}
	if _, present := field(mat_obj, "alphaCutoff"); present {
		cutoff, cutoff_err := factor_number(mat_obj, "alphaCutoff", 0.5)
		if cutoff_err != .None {
			return material, cutoff_err
		}
		if cutoff < 0 || cutoff > 1 {
			logs.debug(
				.Gltf,
				"material %d: alphaCutoff is %v, clamped to 0 to 1",
				material_index,
				cutoff,
			)
		}
		material.factors.alpha_cutoff = vmath.saturate(f32(cutoff))
	}
	extensions: json.Object
	has_extensions := false
	if ext_value, present := field(mat_obj, "extensions"); present {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return material, asset.fail(.Gltf, .MalformedGltf, "material %d: extensions is %s, it must be an object", material_index, kind_name(ext_value))
		}
		extensions = ext_obj
		has_extensions = true
		if ext_err := decode_ext_clearcoat(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_specular(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_sheen(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_retroreflection(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_anisotropy(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_iridescence(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_transmission(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_volume(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_ior(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_emissive_strength(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
		if ext_err := decode_ext_unlit(doc, extensions, &material); ext_err != .None {
			return material, ext_err
		}
	}
	if core_err := decode_pbr_factors(mat_obj, &material); core_err != .None {
		return material, core_err
	}
	for slot in pbr.Texture_Slot {
		if slot == .Occlusion {
			continue
		}
		source := SLOT_SOURCES[slot]
		parent, has_parent, parent_err := resolve_slot_parent(mat_obj, extensions, has_extensions, source.parent)
		if parent_err != .None {
			return material, parent_err
		}
		if !has_parent {
			continue
		}
		if slot_err := decode_slot_texture(doc, &material, parent, source.key, slot); slot_err != .None {
			return material, slot_err
		}
	}
	return material, .None
}
