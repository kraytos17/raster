package surface

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:time"
import "src:asset"
import "src:gltf/document"
import "src:images"
import "src:logs"
import "src:texture"

@(private = "file")
image_bytes :: proc(
	doc: ^Source,
	image_index: int,
) -> (
	data: []byte,
	owned: bool,
	err: asset.Error,
) {
	images := document.array_field(doc.root, "images") or_return

	image_obj := document.object_at(images, image_index) or_return
	if view_value, present := image_obj["bufferView"]; present {
		view_index, view_ok := document.gltf_int(view_value)
		if !view_ok {
			return nil, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"image %d: bufferView is %s (numeric value %v), it must be a whole number",
				image_index,
				document.kind_name(view_value),
				document.float(view_value) or_else 0,
			)
		}

		views := document.array_field(doc.root, "bufferViews") or_return

		view := document.object_at(views, view_index) or_return

		buffer_index, offset := document.view_source(doc, view_index, view) or_return

		length, length_err := document.int_field(view, "byteLength", -1)
		if length_err != .None || length < 0 {
			return nil, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"image %d: bufferView %d has byteLength %d (read error: %v), it must be 0 or more",
				image_index,
				view_index,
				length,
				length_err,
			)
		}

		buffer := doc.buffers[buffer_index].data
		if offset < 0 || offset + length > len(buffer) {
			return nil, false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"image %d: bufferView %d wants %d bytes at offset %d, buffer %d has only %d",
				image_index,
				view_index,
				length,
				offset,
				buffer_index,
				len(buffer),
			)
		}
		return buffer[offset:offset + length], false, .None
	}

	uri_value, has_uri := image_obj["uri"]
	if !has_uri {
		return nil, false, asset.fail(
			.Gltf,
			.MalformedGltf,
			"image %d has neither a bufferView nor a uri",
			image_index,
		)
	}

	uri, is_string := uri_value.(json.String)
	if !is_string {
		return nil, false, asset.fail(
			.Gltf,
			.MalformedGltf,
			"image %d: uri is %s, it must be a string",
			image_index,
			document.kind_name(uri_value),
		)
	}
	if strings.has_prefix(string(uri), "data:") {
		decoded := document.decode_data_uri(string(uri), doc.allocator) or_return
		return decoded, true, .None
	}

	path := document.join_relative(doc, string(uri)) or_return

	defer delete(path, doc.allocator)
	contents, read_err := os.read_entire_file(path, doc.allocator)
	if read_err != nil {
		return nil, false, asset.fail(
			.Gltf,
			.FileNotFound,
			"image %d: cannot read %q: %v",
			image_index,
			path,
			read_err,
		)
	}
	return contents, true, .None
}

resolve_texture_sampler :: proc(
	doc: ^Source,
	texture_obj: json.Object,
) -> (
	state: texture.Sampler,
	err: asset.Error,
) {
	state = {
		wrap_s     = .Repeat,
		wrap_t     = .Repeat,
		mag_filter = .Linear,
		min_filter = .Linear_Mipmap_Linear,
		anisotropy = 1,
	}

	sampler_index := document.int_field(texture_obj, "sampler", -1) or_return
	if sampler_index >= 0 {
		defer if err != .None {
			logs.debug(.Gltf, "in sampler %d", sampler_index)
		}
		samplers := document.array_field(doc.root, "samplers") or_return

		sampler_obj := document.object_at(samplers, sampler_index) or_return

		s_err, t_err: asset.Error
		state.wrap_s, s_err = sampler_wrap(sampler_obj, "wrapS")
		if s_err != .None {
			return {}, s_err
		}

		state.wrap_t, t_err = sampler_wrap(sampler_obj, "wrapT")
		if t_err != .None {
			return {}, t_err
		}

		mag_value := document.int_field(sampler_obj, "magFilter", 9729) or_return
		switch mag_value {
		case 9728:
			state.mag_filter = .Nearest
		case 9729:
			state.mag_filter = .Linear
		case:
			return {}, asset.fail(.Gltf, .MalformedGltf, "sampler %d: magFilter is %d, allowed are 9728 and 9729", sampler_index, mag_value)
		}

		min_value := document.int_field(sampler_obj, "minFilter", 9987) or_return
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
			return {}, asset.fail(.Gltf, .MalformedGltf, "sampler %d: minFilter is %d, allowed are 9728, 9729 and 9984 to 9987", sampler_index, min_value)
		}

		aniso_value := document.int_field(sampler_obj, "anisotropy", 1) or_return
		if aniso_value < 1 || aniso_value > 16 {
			logs.debug(
				.Gltf,
				"sampler %d: anisotropy is %d, clamped to 1 to 16",
				sampler_index,
				aniso_value,
			)
		}
		state.anisotropy = clamp(f32(aniso_value), 1, 16)
	}
	return state, .None
}

load_texture :: proc(
	doc: ^Source,
	texture_info: json.Object,
	color_space: texture.Color_Space,
) -> (
	result_tex: texture.Texture,
	result_err: asset.Error,
) {
	texture_index, index_err := document.int_field(texture_info, "index", -1)
	if index_err != .None || texture_index < 0 {
		return {}, asset.fail(.Gltf, .MalformedGltf, "texture info: index is %d or missing (read error: %v), it must be 0 or more", texture_index, index_err)
	}

	textures := document.array_field(doc.root, "textures") or_return

	texture_obj, tex_obj_err := document.object_at(textures, texture_index)
	if tex_obj_err != .None {
		logs.debug(.Gltf, "in texture %d of %d", texture_index, len(textures))
		return {}, tex_obj_err
	}

	source_index, source_err := texture_source_index(texture_obj)
	if source_err != .None {
		logs.debug(.Gltf, "in texture %d", texture_index)
		return {}, source_err
	}

	sampler, sampler_err := resolve_texture_sampler(doc, texture_obj)
	if sampler_err != .None {
		logs.debug(.Gltf, "in texture %d", texture_index)
		return {}, sampler_err
	}

	tex: texture.Texture
	if job := find_job(doc.prebuilt, source_index, color_space); job != nil {
		if job.err != .None {
			logs.debug(.Gltf, "in texture %d, image %d", texture_index, source_index)
			return {}, job.err
		}
		tex = texture.share(&job.tex)
	} else {
		err: asset.Error
		if tex, err = build_texture(doc, source_index, color_space); err != .None {
			return {}, err
		}
	}

	tex.sampler = sampler
	return tex, .None
}

// Decodes and mip-builds one entry of `images`, with the default sampler. Only
// reads `doc`, so calls may run at the same time.
build_texture :: proc(
	doc: ^Source,
	source_index: int,
	color_space: texture.Color_Space,
) -> (
	texture.Texture,
	asset.Error,
) {
	start := time.tick_now()
	data, owned, bytes_err := image_bytes(doc, source_index)
	if bytes_err != .None {
		logs.debug(.Gltf, "in image %d", source_index)
		return {}, bytes_err
	}
	defer if owned {
		delete(data, doc.allocator)
	}

	decoded, decode_err := images.load(data, doc.allocator)
	pixels, width, height := decoded.pixels, decoded.width, decoded.height
	if decode_err != .None {
		logs.debug(.Gltf, "in image %d, %d bytes", source_index, len(data))
		return {}, decode_err
	}

	defer delete(pixels, doc.allocator)
	tex, tex_err := texture.init(width, height, pixels, .Tiled_4x4, color_space, doc.allocator)
	if tex_err != .None {
		return {}, asset.fail(.Gltf, texture.asset_error(tex_err), "image %d: cannot make a texture of %dx%d pixels: %v", source_index, width, height, tex_err)
	}
	logs.debug(
		.Gltf,
		"image %d: %dx%d from %d KB, %d mip levels, %.1f ms",
		source_index,
		width,
		height,
		len(data) / 1024,
		len(tex.levels),
		time.duration_milliseconds(time.tick_since(start)),
	)
	return tex, .None
}

// EXT_texture_webp's source replaces the plain one when present.
texture_source_index :: proc(texture_obj: json.Object) -> (int, asset.Error) {
	source_obj := texture_obj
	if extensions_value, has_extensions := texture_obj["extensions"]; has_extensions {
		extensions, extensions_ok := (extensions_value).(json.Object)
		if !extensions_ok {
			return 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"texture: extensions is %s, it must be an object",
				document.kind_name(extensions_value),
			)
		}
		// Each of these names another image in place of the plain source.
		for name in ([]string{"EXT_texture_webp", "KHR_texture_basisu"}) {
			value := extensions[name] or_continue
			replacement, is_object := (value).(json.Object)
			if !is_object {
				return 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"texture: extension %q is %s, it must be an object",
					name,
					document.kind_name(value),
				)
			}
			source_obj = replacement
		}
	}

	index, err := document.int_field(source_obj, "source", -1)
	if err != .None || index < 0 {
		return 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"texture: source is %d or missing (read error: %v), it must be an image index of 0 or more",
			index,
			err,
		)
	}
	return index, .None
}

@(private = "file")
Wrap_Code :: enum u32 {
	Repeat          = 10497,
	Clamp_To_Edge   = 33071,
	Mirrored_Repeat = 33648,
}

@(private = "file")
sampler_wrap :: proc(sampler: json.Object, key: string) -> (texture.Wrap, asset.Error) {
	mode, err := document.int_field(sampler, key, int(Wrap_Code.Repeat))
	if err != .None {
		return .Repeat, err
	}
	code := Wrap_Code(mode)
	if code == .Repeat {
		return .Repeat, .None
	}
	if code == .Clamp_To_Edge {
		return .Clamp_To_Edge, .None
	}
	if code == .Mirrored_Repeat {
		return .Mirrored_Repeat, .None
	}
	return .Repeat, asset.fail(
		.Gltf,
		.MalformedGltf,
		"%s is %d, allowed are 10497, 33071 and 33648",
		key,
		mode,
	)
}
