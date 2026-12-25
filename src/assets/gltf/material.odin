package gltf

import json "core:encoding/json"
import "src:assets"
import "src:memory/texture"
import "src:pbr"
import "src:vmath"

@(private = "file")
texture_info_coord :: proc(info: json.Object) -> (int, assets.Asset_Error) {
	// Extension texCoord overrides the texture-info texCoord (spec).
	if ext_value, has_ext := field(info, "extensions"); has_ext {
		extensions, ext_ok := as_object(ext_value)
		if !ext_ok {
			return 0, .MalformedGltf
		}
		if tf_value, has_tf := field(extensions, "KHR_texture_transform"); has_tf {
			tf, tf_ok := as_object(tf_value)
			if !tf_ok {
				return 0, .MalformedGltf
			}
			if coord_value, present := field(tf, "texCoord"); present {
				coord, coord_ok := gltf_int(coord_value)
				if !coord_ok {
					return 0, .MalformedGltf
				}
				if coord < 0 {
					return 0, .MalformedGltf
				}
				return coord, .None
			}
		}
	}

	coord, err := int_field(info, "texCoord", 0)
	if err != .None {
		return 0, err
	}
	if coord < 0 {
		return 0, .MalformedGltf
	}
	return coord, .None
}

@(private = "file")
texture_info_transform :: proc(
	info: json.Object,
) -> (
	transform: pbr.Uv_Transform,
	present: bool,
	err: assets.Asset_Error,
) {
	extensions_value, has_ext := field(info, "extensions")
	if !has_ext {
		return {}, false, .None
	}

	extensions, ext_ok := as_object(extensions_value)
	if !ext_ok {
		return {}, false, .MalformedGltf
	}

	tf_value, has_tf := field(extensions, "KHR_texture_transform")
	if !has_tf {
		return {}, false, .None
	}

	tf, tf_ok := as_object(tf_value)
	if !tf_ok {
		return {}, false, .MalformedGltf
	}

	offset, off_err := number_array(tf, "offset", 2, {0, 0})
	if off_err != .None {
		return {}, false, off_err
	}

	scale, scale_err := number_array(tf, "scale", 2, {1, 1})
	if scale_err != .None {
		return {}, false, scale_err
	}

	rotation, rot_err := factor_number(tf, "rotation", 0)
	if rot_err != .None {
		return {}, false, rot_err
	}
	return {
			offset = {f32(offset[0]), f32(offset[1])},
			rotation = f32(rotation),
			scale = {f32(scale[0]), f32(scale[1])},
		},
		true,
		.None
}

@(private)
factor_number :: proc(obj: json.Object, key: string, fallback: f64) -> (f64, assets.Asset_Error) {
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	number, ok := float(value)
	if !ok {
		return 0, .MalformedGltf
	}
	return number, .None
}

// Shared texture-info decode for every material texture slot: object
// assert, texture load, texcoord, and optional KHR_texture_transform.
// On error the loaded texture (if any) is destroyed here; callers keep
// their destroy-on-error discipline for already-stored slots.
@(private)
decode_material_texture :: proc(
	doc: ^Doc,
	info_value: json.Value,
	color_space: texture.Color_Space,
) -> (
	tex: texture.Texture2D,
	coord: int,
	transform: pbr.Uv_Transform,
	transform_present: bool,
	err: assets.Asset_Error,
) {
	info, info_ok := as_object(info_value)
	if !info_ok {
		return {}, 0, {}, false, .MalformedGltf
	}

	tex, err = load_texture(doc, info, color_space)
	if err != .None {
		return {}, 0, {}, false, err
	}

	coord_err: assets.Asset_Error
	coord, coord_err = texture_info_coord(info)
	if coord_err != .None {
		texture.destroy(&tex)
		return {}, 0, {}, false, coord_err
	}

	transform_err: assets.Asset_Error
	transform, transform_present, transform_err = texture_info_transform(info)
	if transform_err != .None {
		texture.destroy(&tex)
		return {}, 0, {}, false, transform_err
	}
	return tex, coord, transform, transform_present, .None
}

@(private)
decode_pbr_core :: proc(
	doc: ^Doc,
	mat_obj: json.Object,
	material: ^assets.Loaded_Pbr_Material,
) -> assets.Asset_Error {
	pbr_value, has_pbr := field(mat_obj, "pbrMetallicRoughness")
	if !has_pbr {
		return .None
	}

	pbr_obj, pbr_ok := as_object(pbr_value)
	if !pbr_ok {
		assets.loaded_pbr_material_destroy(material)
		return .MalformedGltf
	}
	if factor_value, present := field(pbr_obj, "baseColorFactor"); present {
		factor, factor_ok := as_array(factor_value)
		if !factor_ok || len(factor) > 4 {
			assets.loaded_pbr_material_destroy(material)
			return .MalformedGltf
		}

		channels: [3]f64 = {1, 1, 1}
		for index in 0 ..< min(len(factor), 3) {
			number, num_ok := float(factor[index])
			if !num_ok {
				assets.loaded_pbr_material_destroy(material)
				return .MalformedGltf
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
				assets.loaded_pbr_material_destroy(material)
				return .MalformedGltf
			}
			material.factors.alpha = vmath.saturate(f32(alpha_num))
		}
	}

	metallic, metallic_err := factor_number(pbr_obj, "metallicFactor", 1)
	if metallic_err != .None {
		assets.loaded_pbr_material_destroy(material)
		return metallic_err
	}

	material.factors.metallic = vmath.saturate(f32(metallic))
	roughness, roughness_err := factor_number(pbr_obj, "roughnessFactor", 1)
	if roughness_err != .None {
		assets.loaded_pbr_material_destroy(material)
		return roughness_err
	}

	material.factors.perceptual_roughness = vmath.saturate(f32(roughness))

	if err := decode_texture_slot(
		doc,
		material,
		pbr_obj,
		"baseColorTexture",
		.Srgb,
		{
			&material.base_color_texture,
			&material.has_base_color_texture,
			&material.factors.base_texcoord,
			&material.factors.base_transform,
		},
	); err != .None {
		return err
	}
	return decode_texture_slot(
		doc,
		material,
		pbr_obj,
		"metallicRoughnessTexture",
		.Encoded_Bytes,
		{
			&material.metallic_roughness_texture,
			&material.has_metallic_roughness_texture,
			&material.factors.mr_texcoord,
			&material.factors.mr_transform,
		},
	)
}

// Where one material texture slot stores what it decodes.
@(private)
Texture_Dest :: struct {
	tex:       ^texture.Texture2D,
	has:       ^bool,
	texcoord:  ^int,
	transform: ^pbr.Uv_Transform,
}

// Decodes `key` of `parent` into `dest` if present. Destroys `material` on error.
@(private)
decode_texture_slot :: proc(
	doc: ^Doc,
	material: ^assets.Loaded_Pbr_Material,
	parent: json.Object,
	key: string,
	color_space: texture.Color_Space,
	dest: Texture_Dest,
) -> assets.Asset_Error {
	info_value, present := field(parent, key)
	if !present {
		return .None
	}

	tex, coord, tf, tf_present, err := decode_material_texture(doc, info_value, color_space)
	if err != .None {
		assets.loaded_pbr_material_destroy(material)
		return err
	}

	dest.tex^ = tex
	dest.has^ = true
	dest.texcoord^ = coord
	if tf_present {
		dest.transform^ = tf
	}
	return .None
}

decode_material :: proc(
	doc: ^Doc,
	material_index: int,
) -> (
	material: assets.Loaded_Pbr_Material,
	err: assets.Asset_Error,
) {
	material.factors = pbr.material_default()
	if material_index < 0 {
		return material, .None
	}

	materials, materials_err := array_field(doc.root, "materials")
	if materials_err != .None {
		return {}, materials_err
	}

	mat_obj, mat_obj_err := object_at(materials, material_index)
	if mat_obj_err != .None {
		return {}, mat_obj_err
	}
	if factor_value, present := field(mat_obj, "emissiveFactor"); present {
		factor, factor_ok := as_array(factor_value)
		if !factor_ok || len(factor) > 3 {
			return {}, .MalformedGltf
		}

		channels: [3]f64
		for index in 0 ..< len(factor) {
			number, num_ok := float(factor[index])
			if !num_ok {
				return {}, .MalformedGltf
			}
			channels[index] = number
		}
		// No saturate: emissiveFactor minimum is 0 with no maximum (HDR).
		material.factors.emissive = {f32(channels[0]), f32(channels[1]), f32(channels[2])}
	}
	if slot_err := decode_texture_slot(
		doc,
		&material,
		mat_obj,
		"emissiveTexture",
		.Srgb,
		{
			&material.emissive_texture,
			&material.has_emissive_texture,
			&material.factors.emissive_texcoord,
			&material.factors.emissive_transform,
		},
	); slot_err != .None {
		return {}, slot_err
	}
	if slot_err := decode_texture_slot(
		doc,
		&material,
		mat_obj,
		"normalTexture",
		.Encoded_Bytes,
		{
			&material.normal_map_texture,
			&material.has_normal_map_texture,
			&material.factors.normal_texcoord,
			&material.factors.normal_transform,
		},
	); slot_err != .None {
		return {}, slot_err
	}
	if info_value, present := field(mat_obj, "occlusionTexture"); present {
		info, info_ok := as_object(info_value)
		if !info_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		strength, strength_err := factor_number(info, "strength", 1)
		if strength_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, strength_err
		}

		material.factors.occlusion_strength = vmath.saturate(f32(strength))
		if slot_err := decode_texture_slot(
			doc,
			&material,
			mat_obj,
			"occlusionTexture",
			.Encoded_Bytes,
			{
				&material.occlusion_texture,
				&material.has_occlusion_texture,
				&material.factors.occlusion_texcoord,
				&material.factors.occlusion_transform,
			},
		); slot_err != .None {
			return {}, slot_err
		}
	}
	if ds_value, present := field(mat_obj, "doubleSided"); present {
		ds, ds_ok := ds_value.(json.Boolean)
		if !ds_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		material.factors.double_sided = bool(ds)
	}
	if mode_value, present := field(mat_obj, "alphaMode"); present {
		mode_name, mode_ok := mode_value.(json.String)
		if !mode_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		switch mode_name {
		case "OPAQUE":
		case "MASK":
			material.factors.alpha_mode = .Mask
		case "BLEND":
			material.factors.alpha_mode = .Blend
		case:
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
	}
	if _, present := field(mat_obj, "alphaCutoff"); present {
		cutoff, cutoff_err := factor_number(mat_obj, "alphaCutoff", 0.5)
		if cutoff_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, cutoff_err
		}
		material.factors.alpha_cutoff = vmath.saturate(f32(cutoff))
	}
	if ext_value, present := field(mat_obj, "extensions"); present {
		extensions, ext_ok := as_object(ext_value)
		if !ext_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		if ext_err := decode_ext_clearcoat(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_specular(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_sheen(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_anisotropy(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_iridescence(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_transmission(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_volume(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_ior(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_emissive_strength(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
		if ext_err := decode_ext_unlit(doc, extensions, &material); ext_err != .None {
			return {}, ext_err
		}
	}
	if core_err := decode_pbr_core(doc, mat_obj, &material); core_err != .None {
		return {}, core_err
	}
	return material, .None
}
