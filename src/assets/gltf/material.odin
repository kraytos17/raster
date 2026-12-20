package gltf

import json "core:encoding/json"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:os"
import "core:strings"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is
@(private = "file")
gltf_image_bytes :: proc(
	doc: ^Doc,
	image_index: int,
) -> (
	data: []byte,
	owned: bool,
	err: assets.Asset_Error,
) {
	images, images_err := gltf_array_field(doc.root, "images")
	if images_err != .None {
		return nil, false, images_err
	}

	image_obj, obj_err := gltf_object_at(images, image_index)
	if obj_err != .None {
		return nil, false, obj_err
	}
	if view_value, present := gltf_field(image_obj, "bufferView"); present {
		view_index, view_ok := gltf_int(view_value)
		if !view_ok {
			return nil, false, .MalformedGltf
		}

		views, views_err := gltf_array_field(doc.root, "bufferViews")
		if views_err != .None {
			return nil, false, views_err
		}

		view, view_obj_err := gltf_object_at(views, view_index)
		if view_obj_err != .None {
			return nil, false, view_obj_err
		}

		buffer_index, buffer_err := gltf_int_field(view, "buffer", -1)
		if buffer_err != .None || buffer_index < 0 || buffer_index >= len(doc.buffers) {
			return nil, false, .MalformedGltf
		}

		offset, _ := gltf_int_field(view, "byteOffset", 0)
		length, length_err := gltf_int_field(view, "byteLength", -1)
		if length_err != .None || length < 0 {
			return nil, false, .MalformedGltf
		}

		buffer := doc.buffers[buffer_index].data
		if offset < 0 || offset + length > len(buffer) {
			return nil, false, .MalformedGltf
		}
		return buffer[offset:offset + length], false, .None
	}

	uri_value, has_uri := gltf_field(image_obj, "uri")
	if !has_uri {
		return nil, false, .MalformedGltf
	}

	uri, is_string := uri_value.(json.String)
	if !is_string {
		return nil, false, .MalformedGltf
	}
	if strings.has_prefix(string(uri), "data:") {
		decoded, dec_err := gltf_decode_data_uri(string(uri), doc.allocator)
		if dec_err != .None {
			return nil, false, dec_err
		}
		return decoded, true, .None
	}

	path, path_err := gltf_join_relative(doc, string(uri))
	if path_err != .None {
		return nil, false, path_err
	}

	defer delete(path, doc.allocator)
	contents, read_err := os.read_entire_file(path, doc.allocator)
	if read_err != nil {
		return nil, false, .FileNotFound
	}
	return contents, true, .None
}

@(private = "file")
gltf_texture_info_coord :: proc(info: json.Object) -> (int, assets.Asset_Error) {
	// Extension texCoord overrides the texture-info texCoord (spec).
	if ext_value, has_ext := gltf_field(info, "extensions"); has_ext {
		extensions, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			return 0, .MalformedGltf
		}
		if tf_value, has_tf := gltf_field(extensions, "KHR_texture_transform"); has_tf {
			tf, tf_ok := gltf_as_object(tf_value)
			if !tf_ok {
				return 0, .MalformedGltf
			}
			if coord_value, present := gltf_field(tf, "texCoord"); present {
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

	coord, err := gltf_int_field(info, "texCoord", 0)
	if err != .None {
		return 0, err
	}
	if coord < 0 {
		return 0, .MalformedGltf
	}
	return coord, .None
}

@(private = "file")
gltf_texture_info_transform :: proc(
	info: json.Object,
) -> (
	transform: pbr.Uv_Transform,
	present: bool,
	err: assets.Asset_Error,
) {
	extensions_value, has_ext := gltf_field(info, "extensions")
	if !has_ext {
		return {}, false, .None
	}

	extensions, ext_ok := gltf_as_object(extensions_value)
	if !ext_ok {
		return {}, false, .MalformedGltf
	}

	tf_value, has_tf := gltf_field(extensions, "KHR_texture_transform")
	if !has_tf {
		return {}, false, .None
	}

	tf, tf_ok := gltf_as_object(tf_value)
	if !tf_ok {
		return {}, false, .MalformedGltf
	}

	offset, off_err := gltf_number_array(tf, "offset", 2, {0, 0})
	if off_err != .None {
		return {}, false, off_err
	}

	scale, scale_err := gltf_number_array(tf, "scale", 2, {1, 1})
	if scale_err != .None {
		return {}, false, scale_err
	}

	rotation, rot_err := gltf_factor_number(tf, "rotation", 0)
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
gltf_image_pixels_to_u32 :: proc(
	pixels: []byte,
	width, height, channels, depth: int,
	allocator := context.allocator,
) -> (
	result: []u32,
	err: assets.Asset_Error,
) {
	if width <= 0 || height <= 0 {
		return nil, .UnsupportedGltf
	}
	if (channels < 1 || channels > 4) || (depth != 8 && depth != 16) {
		return nil, .UnsupportedGltf
	}

	bytes_per_channel := depth / 8
	if len(pixels) != width * height * channels * bytes_per_channel {
		return nil, .UnsupportedGltf
	}

	result = make([]u32, width * height, allocator)
	for index in 0 ..< width * height {
		src := index * channels * bytes_per_channel
		hi := bytes_per_channel - 1
		gray := pixels[src + hi]
		r, g, b := gray, gray, gray
		a: byte = 255
		if channels == 2 {
			a = pixels[src + bytes_per_channel + hi]
		} else if channels >= 3 {
			r = pixels[src + hi]
			g = pixels[src + bytes_per_channel + hi]
			b = pixels[src + 2 * bytes_per_channel + hi]
			if channels == 4 {
				a = pixels[src + 3 * bytes_per_channel + hi]
			}
		}
		result[index] = u32(a) << 24 | u32(r) << 16 | u32(g) << 8 | u32(b)
	}
	return result, .None
}

@(private = "file")
gltf_load_texture :: proc(
	doc: ^Doc,
	texture_info: json.Object,
	color_space: memory.Texture_Color_Space,
) -> (
	memory.Texture2D,
	assets.Asset_Error,
) {
	texture_index, index_err := gltf_int_field(texture_info, "index", -1)
	if index_err != .None || texture_index < 0 {
		return {}, .MalformedGltf
	}

	textures, textures_err := gltf_array_field(doc.root, "textures")
	if textures_err != .None {
		return {}, textures_err
	}

	texture_obj, tex_obj_err := gltf_object_at(textures, texture_index)
	if tex_obj_err != .None {
		return {}, tex_obj_err
	}

	source_index, source_err := gltf_int_field(texture_obj, "source", -1)
	if source_err != .None || source_index < 0 {
		return {}, .MalformedGltf
	}

	wrap_s, wrap_t := memory.Texture_Wrap.Repeat, memory.Texture_Wrap.Repeat
	mag_filter := memory.Texture_Filter.Linear
	min_filter := memory.Texture_Min_Filter.Linear_Mipmap_Linear
	anisotropy := f32(1)
	sampler_index, sampler_err := gltf_int_field(texture_obj, "sampler", -1)
	if sampler_err != .None {
		return {}, sampler_err
	}
	if sampler_index >= 0 {
		samplers, samplers_err := gltf_array_field(doc.root, "samplers")
		if samplers_err != .None {
			return {}, samplers_err
		}

		sampler_obj, sampler_obj_err := gltf_object_at(samplers, sampler_index)
		if sampler_obj_err != .None {
			return {}, sampler_obj_err
		}

		s_err, t_err: assets.Asset_Error
		wrap_s, s_err = gltf_sampler_wrap(sampler_obj, "wrapS")
		if s_err != .None {
			return {}, s_err
		}

		wrap_t, t_err = gltf_sampler_wrap(sampler_obj, "wrapT")
		if t_err != .None {
			return {}, t_err
		}

		mag_value, mag_err := gltf_int_field(sampler_obj, "magFilter", 9729)
		if mag_err != .None {
			return {}, mag_err
		}
		switch mag_value {
		case 9728:
			mag_filter = .Nearest
		case 9729:
			mag_filter = .Linear
		case:
			return {}, .MalformedGltf
		}

		min_value, min_err := gltf_int_field(sampler_obj, "minFilter", 9987)
		if min_err != .None {
			return {}, min_err
		}
		switch min_value {
		case 9728:
			min_filter = .Nearest
		case 9729:
			min_filter = .Linear
		case 9984:
			min_filter = .Nearest_Mipmap_Nearest
		case 9985:
			min_filter = .Nearest_Mipmap_Linear
		case 9986:
			min_filter = .Linear_Mipmap_Nearest
		case 9987:
			min_filter = .Linear_Mipmap_Linear
		case:
			return {}, .MalformedGltf
		}

		aniso_value, aniso_err := gltf_int_field(sampler_obj, "anisotropy", 1)
		if aniso_err != .None {
			return {}, aniso_err
		}
		anisotropy = clamp(f32(aniso_value), 1, 16)
	}

	data, owned, bytes_err := gltf_image_bytes(doc, source_index)
	if bytes_err != .None {
		return {}, bytes_err
	}
	defer if owned { delete(data, doc.allocator) }

	is_png :=
		len(data) >= 4 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G'
	is_jpeg := len(data) >= 2 && data[0] == 0xFF && data[1] == 0xD8
	if is_png {
		if len(data) < 24 {
			return {}, .MalformedImage
		}

		png_width := u32(data[16]) << 24 | u32(data[17]) << 16 | u32(data[18]) << 8 | u32(data[19])
		png_height :=
			u32(data[20]) << 24 | u32(data[21]) << 16 | u32(data[22]) << 8 | u32(data[23])
		if png_width == 0 ||
		   png_height == 0 ||
		   png_width > 16384 ||
		   png_height > 16384 ||
		   u64(png_width) * u64(png_height) > 64_000_000 {
			return {}, .UnsupportedGltf
		}
	}

	decode_storage := make([]byte, len(data) + 8192, gltf_doc_scratch_allocator(doc))
	defer delete(decode_storage, gltf_doc_scratch_allocator(doc))
	decode_data := decode_storage[:len(data)]
	copy(decode_data, data)

	img: ^image.Image
	img_err: image.Error
	if is_png {
		img, img_err = png.load_from_bytes(decode_data, {.alpha_add_if_missing}, doc.allocator)
	} else if is_jpeg {
		img, img_err = jpeg.load_from_bytes(decode_data, {.alpha_add_if_missing}, doc.allocator)
	} else {
		return {}, .UnsupportedGltf
	}
	if img_err != nil || img == nil {
		if img != nil {
			if is_png {
				png.destroy(img)
			} else {
				jpeg.destroy(img)
			}
		}
		return {}, .MalformedImage
	}
	defer if is_png { png.destroy(img) } else { jpeg.destroy(img) }

	// load_from_bytes can leave img.width unset; the PNG header in the
	// metadata always carries the coded dimensions.
	width := img.width
	height := img.height
	if is_png {
		if info, ok := img.metadata.(^image.PNG_Info); ok && info != nil {
			if width == 0 {
				width = int(u32(info.header.width))
			}
			if height == 0 {
				height = int(u32(info.header.height))
			}
		}
	}

	pixels, pixels_err := gltf_image_pixels_to_u32(
		img.pixels[:],
		width,
		height,
		img.channels,
		img.depth,
		doc.allocator,
	)
	if pixels_err != .None {
		return {}, pixels_err
	}

	defer delete(pixels, doc.allocator)
	tex, tex_err := memory.texture_init(
		width,
		height,
		pixels,
		.Tiled_4x4,
		color_space,
		doc.allocator,
	)
	if tex_err != .None {
		return {}, assets.map_authored_error(tex_err)
	}

	tex.wrap_s = wrap_s
	tex.wrap_t = wrap_t
	tex.mag_filter = mag_filter
	tex.min_filter = min_filter
	tex.anisotropy = anisotropy
	return tex, .None
}

@(private = "file")
gltf_sampler_wrap :: proc(
	sampler: json.Object,
	key: string,
) -> (
	memory.Texture_Wrap,
	assets.Asset_Error,
) {
	mode, err := gltf_int_field(sampler, key, 10497)
	if err != .None {
		return .Repeat, err
	}
	switch mode {
	case 10497:
		return .Repeat, .None
	case 33071:
		return .Clamp_To_Edge, .None
	case 33648:
		return .Mirrored_Repeat, .None
	}
	return .Repeat, .MalformedGltf
}

@(private)
gltf_factor_number :: proc(
	obj: json.Object,
	key: string,
	fallback: f64,
) -> (
	f64,
	assets.Asset_Error,
) {
	value, present := gltf_field(obj, key)
	if !present {
		return fallback, .None
	}

	number, ok := gltf_float(value)
	if !ok {
		return 0, .MalformedGltf
	}
	return number, .None
}

// Shared texture-info decode for every material texture slot: object
// assert, texture load, texcoord, and optional KHR_texture_transform.
// On error the loaded texture (if any) is destroyed here; callers keep
// their destroy-on-error discipline for already-stored slots.
@(private = "file")
gltf_decode_material_texture :: proc(
	doc: ^Doc,
	info_value: json.Value,
	color_space: memory.Texture_Color_Space,
) -> (
	tex: memory.Texture2D,
	coord: int,
	transform: pbr.Uv_Transform,
	transform_present: bool,
	err: assets.Asset_Error,
) {
	info, info_ok := gltf_as_object(info_value)
	if !info_ok {
		return {}, 0, {}, false, .MalformedGltf
	}

	tex, err = gltf_load_texture(doc, info, color_space)
	if err != .None {
		return {}, 0, {}, false, err
	}

	coord_err: assets.Asset_Error
	coord, coord_err = gltf_texture_info_coord(info)
	if coord_err != .None {
		memory.texture_destroy(&tex)
		return {}, 0, {}, false, coord_err
	}

	transform_err: assets.Asset_Error
	transform, transform_present, transform_err = gltf_texture_info_transform(info)
	if transform_err != .None {
		memory.texture_destroy(&tex)
		return {}, 0, {}, false, transform_err
	}
	return tex, coord, transform, transform_present, .None
}

@(private)
gltf_decode_material :: proc(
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

	materials, materials_err := gltf_array_field(doc.root, "materials")
	if materials_err != .None {
		return {}, materials_err
	}

	mat_obj, mat_obj_err := gltf_object_at(materials, material_index)
	if mat_obj_err != .None {
		return {}, mat_obj_err
	}
	if factor_value, present := gltf_field(mat_obj, "emissiveFactor"); present {
		factor, factor_ok := gltf_as_array(factor_value)
		if !factor_ok || len(factor) > 3 {
			return {}, .MalformedGltf
		}

		channels: [3]f64
		for index in 0 ..< len(factor) {
			number, num_ok := gltf_float(factor[index])
			if !num_ok {
				return {}, .MalformedGltf
			}
			channels[index] = number
		}
		// No saturate: emissiveFactor minimum is 0 with no maximum (HDR).
		material.factors.emissive = {f32(channels[0]), f32(channels[1]), f32(channels[2])}
	}
	if info_value, present := gltf_field(mat_obj, "emissiveTexture"); present {
		tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(doc, info_value, .Srgb)
		if tex_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}

		material.emissive_texture = tex
		material.has_emissive_texture = true
		material.factors.emissive_texcoord = coord
		if tf_present {
			material.factors.emissive_transform = tf
		}
	}
	if info_value, present := gltf_field(mat_obj, "occlusionTexture"); present {
		info, info_ok := gltf_as_object(info_value)
		if !info_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		strength, strength_err := gltf_factor_number(info, "strength", 1)
		if strength_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, strength_err
		}

		material.factors.occlusion_strength = vmath.saturate(f32(strength))
		tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
			doc,
			info_value,
			.Encoded_Bytes,
		)
		if tex_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}

		material.occlusion_texture = tex
		material.has_occlusion_texture = true
		material.factors.occlusion_texcoord = coord
		if tf_present {
			material.factors.occlusion_transform = tf
		}
	}
	if ds_value, present := gltf_field(mat_obj, "doubleSided"); present {
		ds, ds_ok := ds_value.(json.Boolean)
		if !ds_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		material.factors.double_sided = bool(ds)
	}
	if mode_value, present := gltf_field(mat_obj, "alphaMode"); present {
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
	if _, present := gltf_field(mat_obj, "alphaCutoff"); present {
		cutoff, cutoff_err := gltf_factor_number(mat_obj, "alphaCutoff", 0.5)
		if cutoff_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, cutoff_err
		}
		material.factors.alpha_cutoff = vmath.saturate(f32(cutoff))
	}
	if ext_value, present := gltf_field(mat_obj, "extensions"); present {
		extensions, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		if coat_value, has_coat := gltf_field(extensions, "KHR_materials_clearcoat"); has_coat {
			coat, coat_ok := gltf_as_object(coat_value)
			if !coat_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			coat_factor, coat_err := gltf_factor_number(coat, "clearcoatFactor", 0)
			if coat_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, coat_err
			}

			material.factors.clearcoat = vmath.saturate(f32(coat_factor))
			coat_rough, coat_rough_err := gltf_factor_number(coat, "clearcoatRoughnessFactor", 0)
			if coat_rough_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, coat_rough_err
			}

			material.factors.clearcoat_roughness = vmath.saturate(f32(coat_rough))
			if info_value, has_info := gltf_field(coat, "clearcoatTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.clearcoat_texture = tex
				material.has_clearcoat_texture = true
				material.factors.clearcoat_texcoord = coord
				if tf_present {
					material.factors.clearcoat_transform = tf
				}
			}
			if info_value, has_info := gltf_field(coat, "clearcoatRoughnessTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.clearcoat_roughness_texture = tex
				material.has_clearcoat_roughness_texture = true
				material.factors.coat_rough_texcoord = coord
				if tf_present {
					material.factors.coat_rough_transform = tf
				}
			}
		}
		if spec_value, has_spec := gltf_field(extensions, "KHR_materials_specular"); has_spec {
			spec, spec_ok := gltf_as_object(spec_value)
			if !spec_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			spec_factor, spec_factor_err := gltf_factor_number(spec, "specularFactor", 1)
			if spec_factor_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, spec_factor_err
			}

			material.factors.specular_factor = vmath.saturate(f32(spec_factor))
			if color_value, has_color := gltf_field(spec, "specularColorFactor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					assets.loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}
				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						assets.loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.specular_color_factor = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}
			if info_value, has_info := gltf_field(spec, "specularTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.specular_texture = tex
				material.has_specular_texture = true
				material.factors.specular_texcoord = coord
				if tf_present {
					material.factors.specular_transform = tf
				}
			}
			if info_value, has_info := gltf_field(spec, "specularColorTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.specular_color_texture = tex
				material.has_specular_color_texture = true
				material.factors.specular_color_texcoord = coord
				if tf_present {
					material.factors.specular_color_transform = tf
				}
			}
		}
		if sheen_value, has_sheen := gltf_field(extensions, "KHR_materials_sheen"); has_sheen {
			sheen, sheen_ok := gltf_as_object(sheen_value)
			if !sheen_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			if color_value, has_color := gltf_field(sheen, "sheenColorFactor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					assets.loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						assets.loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.sheen_color_factor = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}

			sheen_rough, sheen_rough_err := gltf_factor_number(sheen, "sheenRoughnessFactor", 0)
			if sheen_rough_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, sheen_rough_err
			}

			material.factors.sheen_roughness_factor = vmath.saturate(f32(sheen_rough))
			if info_value, has_info := gltf_field(sheen, "sheenColorTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.sheen_color_texture = tex
				material.has_sheen_color_texture = true
				material.factors.sheen_color_texcoord = coord
				if tf_present {
					material.factors.sheen_color_transform = tf
				}
			}
			if info_value, has_info := gltf_field(sheen, "sheenRoughnessTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.sheen_roughness_texture = tex
				material.has_sheen_roughness_texture = true
				material.factors.sheen_roughness_texcoord = coord
				if tf_present {
					material.factors.sheen_roughness_transform = tf
				}
			}
		}
		if aniso_value, has_aniso := gltf_field(extensions, "KHR_materials_anisotropy");
		   has_aniso {
			aniso, aniso_ok := gltf_as_object(aniso_value)
			if !aniso_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			strength, strength_err := gltf_factor_number(aniso, "anisotropyStrength", 0)
			if strength_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, strength_err
			}

			material.factors.anisotropy = vmath.saturate(f32(strength))
			rotation, rotation_err := gltf_factor_number(aniso, "anisotropyRotation", 0)
			if rotation_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, rotation_err
			}

			material.factors.anisotropy_rotation = f32(rotation)
			if info_value, has_info := gltf_field(aniso, "anisotropyTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.anisotropy_texture = tex
				material.has_anisotropy_texture = true
				material.factors.anisotropy_texcoord = coord
				if tf_present {
					material.factors.anisotropy_transform = tf
				}
			}
		}
		if irid_value, has_irid := gltf_field(extensions, "KHR_materials_iridescence"); has_irid {
			irid, irid_ok := gltf_as_object(irid_value)
			if !irid_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			factor, factor_err := gltf_factor_number(irid, "iridescenceFactor", 0)
			if factor_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, factor_err
			}

			material.factors.iridescence = vmath.saturate(f32(factor))
			ior, ior_err := gltf_factor_number(irid, "iridescenceIor", 1.3)
			if ior_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, ior_err
			}
			if ior < 1 || ior > 3 {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_ior = f32(ior)
			thickness_min, tmin_err := gltf_factor_number(irid, "iridescenceThicknessMinimum", 100)
			if tmin_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, tmin_err
			}
			if thickness_min < 0 {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_thickness_minimum = f32(thickness_min)
			thickness_max, tmax_err := gltf_factor_number(irid, "iridescenceThicknessMaximum", 400)
			if tmax_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, tmax_err
			}
			if thickness_max < 0 {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_thickness_maximum = f32(thickness_max)
			if info_value, has_info := gltf_field(irid, "iridescenceTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.iridescence_texture = tex
				material.has_iridescence_texture = true
				material.factors.iridescence_texcoord = coord
				if tf_present {
					material.factors.iridescence_transform = tf
				}
			}
			if info_value, has_info := gltf_field(irid, "iridescenceThicknessTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.iridescence_thickness_texture = tex
				material.has_iridescence_thickness_texture = true
				material.factors.iridescence_thickness_texcoord = coord
				if tf_present {
					material.factors.iridescence_thickness_transform = tf
				}
			}
		}
		if trans_value, has_trans := gltf_field(extensions, "KHR_materials_transmission");
		   has_trans {
			trans, trans_ok := gltf_as_object(trans_value)
			if !trans_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			trans_factor, trans_factor_err := gltf_factor_number(trans, "transmissionFactor", 0)
			if trans_factor_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, trans_factor_err
			}

			material.factors.transmission = vmath.saturate(f32(trans_factor))
			if info_value, has_info := gltf_field(trans, "transmissionTexture"); has_info {
				tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
					doc,
					info_value,
					.Encoded_Bytes,
				)
				if tex_err != .None {
					assets.loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.transmission_texture = tex
				material.has_transmission_texture = true
				material.factors.transmission_texcoord = coord
				if tf_present {
					material.factors.transmission_transform = tf
				}
			}
		}
		if vol_value, has_vol := gltf_field(extensions, "KHR_materials_volume"); has_vol {
			vol, vol_ok := gltf_as_object(vol_value)
			if !vol_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.attenuation_color = {1, 1, 1}
			if color_value, has_color := gltf_field(vol, "attenuationColor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					assets.loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						assets.loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.attenuation_color = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}
			if dist_value, has_dist := gltf_field(vol, "attenuationDistance"); has_dist {
				dist_number, dist_ok := gltf_float(dist_value)
				if !dist_ok || dist_number <= 0 {
					assets.loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}
				material.factors.attenuation_distance = f32(dist_number)
			}
		}
		if ior_value, has_ior := gltf_field(extensions, "KHR_materials_ior"); has_ior {
			ior_obj, ior_ok := gltf_as_object(ior_value)
			if !ior_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			ior, ior_err := gltf_factor_number(ior_obj, "ior", 1.5)
			if ior_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, ior_err
			}
			if ior < 1 {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.ior = f32(ior)
		}
		if es_value, has_es := gltf_field(extensions, "KHR_materials_emissive_strength"); has_es {
			es_obj, es_ok := gltf_as_object(es_value)
			if !es_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			strength, strength_err := gltf_factor_number(es_obj, "emissiveStrength", 1)
			if strength_err != .None {
				assets.loaded_pbr_material_destroy(&material)
				return {}, strength_err
			}
			if strength < 0 {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			s := f32(strength)
			e := material.factors.emissive
			material.factors.emissive = {e.x * s, e.y * s, e.z * s}
		}
		if unlit_value, has_unlit := gltf_field(extensions, "KHR_materials_unlit"); has_unlit {
			if _, unlit_ok := gltf_as_object(unlit_value); !unlit_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.unlit = true
		}
	}

	pbr_value, has_pbr := gltf_field(mat_obj, "pbrMetallicRoughness")
	if !has_pbr {
		return material, .None
	}

	pbr_obj, pbr_ok := gltf_as_object(pbr_value)
	if !pbr_ok {
		assets.loaded_pbr_material_destroy(&material)
		return {}, .MalformedGltf
	}
	if factor_value, present := gltf_field(pbr_obj, "baseColorFactor"); present {
		factor, factor_ok := gltf_as_array(factor_value)
		if !factor_ok || len(factor) > 4 {
			assets.loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		channels: [3]f64 = {1, 1, 1}
		for index in 0 ..< min(len(factor), 3) {
			number, num_ok := gltf_float(factor[index])
			if !num_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			channels[index] = number
		}
		material.factors.base_color = {
			vmath.saturate(f32(channels[0])),
			vmath.saturate(f32(channels[1])),
			vmath.saturate(f32(channels[2])),
		}
		if len(factor) == 4 {
			alpha_num, alpha_ok := gltf_float(factor[3])
			if !alpha_ok {
				assets.loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.alpha = vmath.saturate(f32(alpha_num))
		}
	}

	metallic, metallic_err := gltf_factor_number(pbr_obj, "metallicFactor", 1)
	if metallic_err != .None {
		assets.loaded_pbr_material_destroy(&material)
		return {}, metallic_err
	}

	material.factors.metallic = vmath.saturate(f32(metallic))
	roughness, roughness_err := gltf_factor_number(pbr_obj, "roughnessFactor", 1)
	if roughness_err != .None {
		assets.loaded_pbr_material_destroy(&material)
		return {}, roughness_err
	}

	material.factors.perceptual_roughness = vmath.saturate(f32(roughness))

	Texture_Slot :: struct {
		key:         string,
		color_space: memory.Texture_Color_Space,
	}

	slots := [3]Texture_Slot {
		{"baseColorTexture", .Srgb},
		{"metallicRoughnessTexture", .Encoded_Bytes},
		{"normalTexture", .Encoded_Bytes},
	}
	for slot, slot_index in slots {
		info_value, present := gltf_field(pbr_obj, slot.key)
		if !present {
			continue
		}

		tex, coord, tf, tf_present, tex_err := gltf_decode_material_texture(
			doc,
			info_value,
			slot.color_space,
		)
		if tex_err != .None {
			assets.loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}
		switch slot_index {
		case 0:
			material.base_color_texture = tex
			material.has_base_color_texture = true
			material.factors.base_texcoord = coord
			if tf_present {
				material.factors.base_transform = tf
			}
		case 1:
			material.metallic_roughness_texture = tex
			material.has_metallic_roughness_texture = true
			material.factors.mr_texcoord = coord
			if tf_present {
				material.factors.mr_transform = tf
			}
		case 2:
			material.normal_map_texture = tex
			material.has_normal_map_texture = true
			material.factors.normal_texcoord = coord
			if tf_present {
				material.factors.normal_transform = tf
			}
		}
	}
	return material, .None
}
