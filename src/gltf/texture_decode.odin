package gltf

import "base:intrinsics"
import "core:encoding/json"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:os"
import "core:simd"
import "core:strings"
import "src:asset"
import "src:gltf/ktx2"
import webps "src:gltf/webp"
import "src:manifest"
import "src:texture"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is
@(private = "file")
image_bytes :: proc(doc: ^Doc, image_index: int) -> (data: []byte, owned: bool, err: asset.Error) {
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

@(private)
image_pixels_to_u32 :: proc(
	pixels: []byte,
	width, height, channels, depth: int,
	allocator := context.allocator,
) -> (
	result: []u32,
	err: asset.Error,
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
	err: asset.Error,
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

		s_err, t_err: asset.Error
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

@(private)
load_texture :: proc(
	doc: ^Doc,
	texture_info: json.Object,
	color_space: texture.Color_Space,
) -> (
	texture.Texture,
	asset.Error,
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
	texture.Texture,
	asset.Error,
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

	pixels, width, height, decode_err := decode_image(
		data,
		doc.allocator,
		doc_scratch_allocator(doc),
	)
	if decode_err != .None {
		return {}, decode_err
	}

	defer delete(pixels, doc.allocator)
	return texture_from_pixels(doc, pixels, width, height, color_space, sampler_state)
}

// Decodes a PNG, JPEG, WebP or KTX2 file to 0xAARRGGBB pixels, row by row from the
// top. `scratch` holds the decoder's working copy.
decode_image :: proc(
	data: []byte,
	allocator := context.allocator,
	scratch := context.temp_allocator,
) -> (
	pixels: []u32,
	width, height: int,
	err: asset.Error,
) {
	if webps.is_webp(data) {
		bytes, wide, high, webp_err := webps.decode_webp(data, allocator)
		if webp_err != .None {
			return nil, 0, 0, webp_err
		}

		defer delete(bytes, allocator)
		pixels, err = image_pixels_to_u32(bytes, wide, high, 4, 8, allocator)
		return pixels, wide, high, err
	}
	if ktx2.is_ktx2(data) {
		bytes, wide, high, ktx_err := ktx2.decode(data, allocator)
		if ktx_err != .None {
			return nil, 0, 0, ktx_err
		}

		defer delete(bytes, allocator)
		pixels, err = image_pixels_to_u32(bytes, wide, high, 4, 8, allocator)
		return pixels, wide, high, err
	}

	is_png :=
		len(data) >= 4 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G'
	is_jpeg := len(data) >= 2 && data[0] == 0xFF && data[1] == 0xD8
	if is_png {
		if len(data) < 24 {
			return nil, 0, 0, .MalformedImage
		}

		png_width := u32(data[16]) << 24 | u32(data[17]) << 16 | u32(data[18]) << 8 | u32(data[19])
		png_height :=
			u32(data[20]) << 24 | u32(data[21]) << 16 | u32(data[22]) << 8 | u32(data[23])
		if png_width == 0 ||
		   png_height == 0 ||
		   png_width > 16384 ||
		   png_height > 16384 ||
		   u64(png_width) * u64(png_height) > 64_000_000 {
			return nil, 0, 0, .UnsupportedGltf
		}
	}

	decode_storage := make([]byte, len(data) + 8192, scratch)
	defer delete(decode_storage, scratch)
	decode_data := decode_storage[:len(data)]
	copy(decode_data, data)

	img: ^image.Image
	img_err: image.Error
	if is_png {
		img, img_err = png.load_from_bytes(decode_data, {.alpha_add_if_missing}, allocator)
	} else if is_jpeg {
		img, img_err = jpeg.load_from_bytes(decode_data, {.alpha_add_if_missing}, allocator)
	} else {
		return nil, 0, 0, .UnsupportedGltf
	}
	if img_err != nil || img == nil {
		if img != nil {
			if is_png {
				png.destroy(img)
			} else {
				jpeg.destroy(img)
			}
		}
		return nil, 0, 0, .MalformedImage
	}
	defer if is_png { png.destroy(img) } else { jpeg.destroy(img) }

	// load_from_bytes can leave img.width unset; the PNG header in the
	// metadata always carries the coded dimensions.
	width, height = img.width, img.height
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
	pixels, err = image_pixels_to_u32(
		img.pixels[:],
		width,
		height,
		img.channels,
		img.depth,
		allocator,
	)
	return pixels, width, height, err
}

// EXT_texture_webp's source replaces the plain one when present.
@(private = "file")
texture_source_index :: proc(texture_obj: json.Object) -> (int, asset.Error) {
	source_obj := texture_obj
	if extensions_value, has_extensions := field(texture_obj, "extensions"); has_extensions {
		extensions, extensions_ok := as_object(extensions_value)
		if !extensions_ok {
			return 0, .MalformedGltf
		}
		// Each of these names another image in place of the plain source.
		for name in ([]string{"EXT_texture_webp", "KHR_texture_basisu"}) {
			value := field(extensions, name) or_continue
			replacement, is_object := as_object(value)
			if !is_object {
				return 0, .MalformedGltf
			}
			source_obj = replacement
		}
	}

	index, err := int_field(source_obj, "source", -1)
	if err != .None || index < 0 {
		return 0, .MalformedGltf
	}
	return index, .None
}

// Decoded pixels to a tiled texture with the glTF sampler applied.
@(private = "file")
texture_from_pixels :: proc(
	doc: ^Doc,
	pixels: []u32,
	width, height: int,
	color_space: texture.Color_Space,
	sampler: Texture_Sampler_State,
) -> (
	texture.Texture,
	asset.Error,
) {
	tex, tex_err := texture.init(width, height, pixels, .Tiled_4x4, color_space, doc.allocator)
	if tex_err != .None {
		return {}, manifest.map_authored_error(tex_err)
	}

	tex.wrap_s = sampler.wrap_s
	tex.wrap_t = sampler.wrap_t
	tex.mag_filter = sampler.mag_filter
	tex.min_filter = sampler.min_filter
	tex.anisotropy = sampler.anisotropy
	return tex, .None
}

@(private = "file")
sampler_wrap :: proc(sampler: json.Object, key: string) -> (texture.Wrap, asset.Error) {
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
