package gltf

import "base:intrinsics"
import json "core:encoding/json"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:os"
import "core:simd"
import "core:strings"
import "src:assets"
import "src:memory/texture"
import "src:pbr"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is
@(private = "file")
image_bytes :: proc(
	doc: ^Doc,
	image_index: int,
) -> (
	data: []byte,
	owned: bool,
	err: assets.Asset_Error,
) {
	images, images_err := array_field(doc.root, "images")
	if images_err != .None {
		return nil, false, images_err
	}

	image_obj, obj_err := object_at(images, image_index)
	if obj_err != .None {
		return nil, false, obj_err
	}
	if view_value, present := field(image_obj, "bufferView"); present {
		view_index, view_ok := gltf_int(view_value)
		if !view_ok {
			return nil, false, .MalformedGltf
		}

		views, views_err := array_field(doc.root, "bufferViews")
		if views_err != .None {
			return nil, false, views_err
		}

		view, view_obj_err := object_at(views, view_index)
		if view_obj_err != .None {
			return nil, false, view_obj_err
		}

		buffer_index, offset, source_err := view_source(doc, view_index, view)
		if source_err != .None {
			return nil, false, source_err
		}

		length, length_err := int_field(view, "byteLength", -1)
		if length_err != .None || length < 0 {
			return nil, false, .MalformedGltf
		}

		buffer := doc.buffers[buffer_index].data
		if offset < 0 || offset + length > len(buffer) {
			return nil, false, .MalformedGltf
		}
		return buffer[offset:offset + length], false, .None
	}

	uri_value, has_uri := field(image_obj, "uri")
	if !has_uri {
		return nil, false, .MalformedGltf
	}

	uri, is_string := uri_value.(json.String)
	if !is_string {
		return nil, false, .MalformedGltf
	}
	if strings.has_prefix(string(uri), "data:") {
		decoded, dec_err := decode_data_uri(string(uri), doc.allocator)
		if dec_err != .None {
			return nil, false, dec_err
		}
		return decoded, true, .None
	}

	path, path_err := join_relative(doc, string(uri))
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
image_pixels_to_u32 :: proc(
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
	// Four pixels at a time for 8-bit RGB(A): shuffle decoded bytes into
	// 0xAARRGGBB lanes. The scalar loop below finishes the remainder.
	packed := 0
	if depth == 8 && channels == 4 {
		for ; packed + 4 <= width * height; packed += 4 {
			src := raw_data(pixels[packed * 4:][:16])
			bytes := intrinsics.unaligned_load((^#simd[16]u8)(src))
			shuffled := simd.shuffle(
				bytes,
				bytes,
				2,
				1,
				0,
				3,
				6,
				5,
				4,
				7,
				10,
				9,
				8,
				11,
				14,
				13,
				12,
				15,
			)
			intrinsics.unaligned_store(
				(^#simd[4]u32)(raw_data(result[packed:][:4])),
				transmute(#simd[4]u32)shuffled,
			)
		}
	} else if depth == 8 && channels == 3 {
		// The 16-byte load may read past this group of four pixels, so the
		// last pixels stay on the scalar path.
		for ; packed + 4 <= width * height && packed * 3 + 16 <= len(pixels); packed += 4 {
			src := raw_data(pixels[packed * 3:][:16])
			bytes := intrinsics.unaligned_load((^#simd[16]u8)(src))
			ones := simd.from_array(
				[16]u8{0, 0, 0, 0xFF, 0, 0, 0, 0xFF, 0, 0, 0, 0xFF, 0, 0, 0, 0xFF},
			)
			shuffled := simd.shuffle(
				bytes,
				ones,
				2,
				1,
				0,
				19,
				5,
				4,
				3,
				23,
				8,
				7,
				6,
				27,
				11,
				10,
				9,
				31,
			)
			intrinsics.unaligned_store(
				(^#simd[4]u32)(raw_data(result[packed:][:4])),
				transmute(#simd[4]u32)shuffled,
			)
		}
	}

	for index in packed ..< width * height {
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

@(private)
Texture_Sampler_State :: struct {
	wrap_s:     texture.Wrap,
	wrap_t:     texture.Wrap,
	mag_filter: texture.Filter,
	min_filter: texture.Min_Filter,
	anisotropy: f32,
}

@(private)
resolve_texture_sampler :: proc(
	doc: ^Doc,
	texture_obj: json.Object,
) -> (
	state: Texture_Sampler_State,
	err: assets.Asset_Error,
) {
	state = {
		wrap_s     = .Repeat,
		wrap_t     = .Repeat,
		mag_filter = .Linear,
		min_filter = .Linear_Mipmap_Linear,
		anisotropy = 1,
	}

	sampler_index, sampler_err := int_field(texture_obj, "sampler", -1)
	if sampler_err != .None {
		return {}, sampler_err
	}
	if sampler_index >= 0 {
		samplers, samplers_err := array_field(doc.root, "samplers")
		if samplers_err != .None {
			return {}, samplers_err
		}

		sampler_obj, sampler_obj_err := object_at(samplers, sampler_index)
		if sampler_obj_err != .None {
			return {}, sampler_obj_err
		}

		s_err, t_err: assets.Asset_Error
		state.wrap_s, s_err = sampler_wrap(sampler_obj, "wrapS")
		if s_err != .None {
			return {}, s_err
		}

		state.wrap_t, t_err = sampler_wrap(sampler_obj, "wrapT")
		if t_err != .None {
			return {}, t_err
		}

		mag_value, mag_err := int_field(sampler_obj, "magFilter", 9729)
		if mag_err != .None {
			return {}, mag_err
		}
		switch mag_value {
		case 9728:
			state.mag_filter = .Nearest
		case 9729:
			state.mag_filter = .Linear
		case:
			return {}, .MalformedGltf
		}

		min_value, min_err := int_field(sampler_obj, "minFilter", 9987)
		if min_err != .None {
			return {}, min_err
		}
		switch min_value {
		case 9728:
			state.min_filter = .Nearest
		case 9729:
			state.min_filter = .Linear
		case 9984:
			state.min_filter = .Nearest_Mipmap_Nearest
		case 9985:
			state.min_filter = .Linear_Mipmap_Nearest
		case 9986:
			state.min_filter = .Nearest_Mipmap_Linear
		case 9987:
			state.min_filter = .Linear_Mipmap_Linear
		case:
			return {}, .MalformedGltf
		}

		aniso_value, aniso_err := int_field(sampler_obj, "anisotropy", 1)
		if aniso_err != .None {
			return {}, aniso_err
		}
		state.anisotropy = clamp(f32(aniso_value), 1, 16)
	}
	return state, .None
}

@(private = "file")
load_texture :: proc(
	doc: ^Doc,
	texture_info: json.Object,
	color_space: texture.Color_Space,
) -> (
	texture.Texture2D,
	assets.Asset_Error,
) {
	texture_index, index_err := int_field(texture_info, "index", -1)
	if index_err != .None || texture_index < 0 {
		return {}, .MalformedGltf
	}

	for &job in doc.prebuilt {
		if !job.taken && job.texture_index == texture_index && job.color_space == color_space {
			job.taken = true
			return job.tex, job.err
		}
	}
	return build_texture(doc, texture_index, color_space)
}

// Decodes and mip-builds one entry of `textures`. Only reads `doc`, so calls
// may run at the same time.
@(private)
build_texture :: proc(
	doc: ^Doc,
	texture_index: int,
	color_space: texture.Color_Space,
) -> (
	texture.Texture2D,
	assets.Asset_Error,
) {
	textures, textures_err := array_field(doc.root, "textures")
	if textures_err != .None {
		return {}, textures_err
	}

	texture_obj, tex_obj_err := object_at(textures, texture_index)
	if tex_obj_err != .None {
		return {}, tex_obj_err
	}

	source_index, source_err := texture_source_index(texture_obj)
	if source_err != .None {
		return {}, source_err
	}

	sampler_state, sampler_resolve_err := resolve_texture_sampler(doc, texture_obj)
	if sampler_resolve_err != .None {
		return {}, sampler_resolve_err
	}

	data, owned, bytes_err := image_bytes(doc, source_index)
	if bytes_err != .None {
		return {}, bytes_err
	}
	defer if owned {
		delete(data, doc.allocator)
	}
	if is_webp(data) {
		pixels, width, height, webp_err := decode_webp(data, doc.allocator)
		if webp_err != .None {
			return {}, webp_err
		}

		defer delete(pixels, doc.allocator)
		return texture_from_pixels(doc, pixels, width, height, 4, 8, color_space, sampler_state)
	}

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

	decode_storage := make([]byte, len(data) + 8192, doc_scratch_allocator(doc))
	defer delete(decode_storage, doc_scratch_allocator(doc))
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
	return texture_from_pixels(
		doc,
		img.pixels[:],
		width,
		height,
		img.channels,
		img.depth,
		color_space,
		sampler_state,
	)
}

// EXT_texture_webp's source replaces the plain one when present.
@(private = "file")
texture_source_index :: proc(texture_obj: json.Object) -> (int, assets.Asset_Error) {
	source_obj := texture_obj
	if extensions_value, has_extensions := field(texture_obj, "extensions"); has_extensions {
		extensions, extensions_ok := as_object(extensions_value)
		if !extensions_ok {
			return 0, .MalformedGltf
		}
		if webp_value, has_webp := field(extensions, "EXT_texture_webp"); has_webp {
			webp, webp_ok := as_object(webp_value)
			if !webp_ok {
				return 0, .MalformedGltf
			}
			source_obj = webp
		}
	}

	index, err := int_field(source_obj, "source", -1)
	if err != .None || index < 0 {
		return 0, .MalformedGltf
	}
	return index, .None
}

// Decoded image bytes to a tiled texture with the glTF sampler applied.
@(private = "file")
texture_from_pixels :: proc(
	doc: ^Doc,
	image_pixels: []byte,
	width, height, channels, depth: int,
	color_space: texture.Color_Space,
	sampler: Texture_Sampler_State,
) -> (
	texture.Texture2D,
	assets.Asset_Error,
) {
	pixels, pixels_err := image_pixels_to_u32(
		image_pixels,
		width,
		height,
		channels,
		depth,
		doc.allocator,
	)
	if pixels_err != .None {
		return {}, pixels_err
	}

	defer delete(pixels, doc.allocator)
	tex, tex_err := texture.init(width, height, pixels, .Tiled_4x4, color_space, doc.allocator)
	if tex_err != .None {
		return {}, assets.map_authored_error(tex_err)
	}

	tex.wrap_s = sampler.wrap_s
	tex.wrap_t = sampler.wrap_t
	tex.mag_filter = sampler.mag_filter
	tex.min_filter = sampler.min_filter
	tex.anisotropy = sampler.anisotropy
	return tex, .None
}

@(private = "file")
sampler_wrap :: proc(sampler: json.Object, key: string) -> (texture.Wrap, assets.Asset_Error) {
	mode, err := int_field(sampler, key, 10497)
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
