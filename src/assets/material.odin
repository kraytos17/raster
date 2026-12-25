package assets

import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "src:memory/texture"
import "src:pbr"
import "src:vmath"

Ibl_Environment :: struct {
	irradiance: texture.Environment_Map, // cosine-convolved, divided by pi
	specular:   texture.Environment_Map, // GGX-prefiltered mip chain, roughness 0..1
}

Loaded_Pbr_Material :: struct {
	arena:                             ^vmem.Arena,
	arena_owned:                       bool,
	factors:                           pbr.Material,
	base_color_texture:                texture.Texture2D,
	metallic_roughness_texture:        texture.Texture2D,
	normal_map_texture:                texture.Texture2D,
	emissive_texture:                  texture.Texture2D,
	occlusion_texture:                 texture.Texture2D,
	clearcoat_texture:                 texture.Texture2D,
	clearcoat_roughness_texture:       texture.Texture2D,
	specular_texture:                  texture.Texture2D,
	specular_color_texture:            texture.Texture2D,
	sheen_color_texture:               texture.Texture2D,
	sheen_roughness_texture:           texture.Texture2D,
	anisotropy_texture:                texture.Texture2D,
	transmission_texture:              texture.Texture2D,
	iridescence_texture:               texture.Texture2D,
	iridescence_thickness_texture:     texture.Texture2D,
	environment:                       Ibl_Environment,
	has_base_color_texture:            bool,
	has_metallic_roughness_texture:    bool,
	has_normal_map_texture:            bool,
	has_emissive_texture:              bool,
	has_occlusion_texture:             bool,
	has_clearcoat_texture:             bool,
	has_clearcoat_roughness_texture:   bool,
	has_specular_texture:              bool,
	has_specular_color_texture:        bool,
	has_sheen_color_texture:           bool,
	has_sheen_roughness_texture:       bool,
	has_anisotropy_texture:            bool,
	has_transmission_texture:          bool,
	has_iridescence_texture:           bool,
	has_iridescence_thickness_texture: bool,
	has_environment:                   bool,
}

ibl_environment_destroy :: proc(env: ^Ibl_Environment) {
	texture.environment_map_destroy(&env.irradiance)
	texture.environment_map_destroy(&env.specular)
}

loaded_pbr_material_destroy :: proc(material: ^Loaded_Pbr_Material) {
	if material.arena_owned {
		if material.has_environment {
			ibl_environment_destroy(&material.environment)
		}

		vmem.arena_destroy(material.arena)
		free(material.arena)
		return
	}
	if material.has_base_color_texture {
		texture.destroy(&material.base_color_texture)
	}
	if material.has_metallic_roughness_texture {
		texture.destroy(&material.metallic_roughness_texture)
	}
	if material.has_normal_map_texture {
		texture.destroy(&material.normal_map_texture)
	}
	if material.has_emissive_texture {
		texture.destroy(&material.emissive_texture)
	}
	if material.has_occlusion_texture {
		texture.destroy(&material.occlusion_texture)
	}
	if material.has_clearcoat_texture {
		texture.destroy(&material.clearcoat_texture)
	}
	if material.has_specular_texture {
		texture.destroy(&material.specular_texture)
	}
	if material.has_specular_color_texture {
		texture.destroy(&material.specular_color_texture)
	}
	if material.has_sheen_color_texture {
		texture.destroy(&material.sheen_color_texture)
	}
	if material.has_iridescence_texture {
		texture.destroy(&material.iridescence_texture)
	}
	if material.has_iridescence_thickness_texture {
		texture.destroy(&material.iridescence_thickness_texture)
	}
	if material.has_transmission_texture {
		texture.destroy(&material.transmission_texture)
	}
	if material.has_anisotropy_texture {
		texture.destroy(&material.anisotropy_texture)
	}
	if material.has_sheen_roughness_texture {
		texture.destroy(&material.sheen_roughness_texture)
	}
	if material.has_clearcoat_roughness_texture {
		texture.destroy(&material.clearcoat_roughness_texture)
	}
	if material.has_environment {
		ibl_environment_destroy(&material.environment)
	}
	material^ = {}
}

@(private)
trim_text_line :: proc(text: string) -> string {
	return strings.trim(text, " \t\r\n")
}

// Next non-empty, comment-stripped line from `rest` (advanced in place), or
// ok=false at end of input. Shared by the .rmat and OBJ parsers.
@(private)
next_text_line :: proc(rest: ^string) -> (line: string, ok: bool) {
	for len(rest^) > 0 {
		newline := strings.index_byte(rest^, '\n')
		line_raw := rest^ if newline < 0 else rest^[:newline]
		rest^ = "" if newline < 0 else rest^[newline + 1:]
		line = trim_text_line(line_raw)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		if comment := strings.index_byte(line, '#'); comment >= 0 {
			line = trim_text_line(line[:comment])
		}
		if len(line) == 0 {
			continue
		}
		return line, true
	}
	return "", false
}

@(private = "file")
has_material_separator :: proc(text: string) -> bool {
	return strings.index_any(text, " \t") >= 0
}

// Joins a descriptor-relative path. Absolute and empty paths are invalid.
// The returned string is allocated with `allocator` and owned by the caller.
@(private = "file")
resolve_texture_path :: proc(
	base_directory, relative: string,
	allocator := context.allocator,
) -> (
	path: string,
	err: Asset_Error,
) {
	if len(relative) == 0 || filepath.is_abs(relative) {
		return "", .InvalidMaterialPath
	}

	joined, join_err := filepath.join({base_directory, relative}, allocator)
	if join_err != nil {
		return "", .AllocationFailed
	}
	return joined, .None
}

@(private = "file")
map_pbr_parse_error :: proc(err: pbr.Material_Parse_Error) -> Asset_Error {
	// Empty and Malformed both surface as malformed sidecars here.
	return err == .None ? .None : .MalformedMaterial
}

map_authored_error :: proc(err: texture.Error) -> Asset_Error {
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .AllocationFailed
	case .Authored_Chain_Empty,
	     .Authored_Trailing_Levels,
	     .Authored_Dimensions,
	     .Authored_Chain_Incomplete,
	     .Invalid_Dimensions,
	     .Pixel_Count_Mismatch,
	     .Empty_Mip_Chain:
		return .MalformedMaterial
	}
	return .MalformedMaterial
}

@(private = "file")
release_images :: proc(images: ^[dynamic]Tga_Image) {
	for image in images^ {
		delete(image.pixels)
	}
	delete(images^)
}

// Manifest: `irradiance path` (exactly once) and one or more `specular_mip path`
// entries, finest to coarsest, each a complete halving chain of TGA images.
load_ibl_environment_buffer :: proc(
	source: string,
	base_directory: string,
) -> (
	env: Ibl_Environment,
	err: Asset_Error,
) {
	irradiance: texture.Texture2D
	have_irradiance := false
	images: [dynamic]Tga_Image
	defer release_images(&images)

	rest := source
	for line, ok := next_text_line(&rest); ok; line, ok = next_text_line(&rest) {
		separator := strings.index_any(line, " \t")
		if separator < 0 {
			return {}, fail_ibl(&irradiance, .MalformedMaterial)
		}

		key := line[:separator]
		relative := trim_text_line(line[separator + 1:])
		if len(relative) == 0 || has_material_separator(relative) {
			return {}, fail_ibl(&irradiance, .MalformedMaterial)
		}

		path, path_err := resolve_texture_path(base_directory, relative)
		if path_err != .None {
			return {}, fail_ibl(&irradiance, path_err)
		}

		image, image_err := load_tga(path)
		delete(path)
		if image_err != .None {
			return {}, fail_ibl(&irradiance, image_err)
		}
		switch key {
		case "irradiance":
			if have_irradiance {
				delete(image.pixels)
				return {}, fail_ibl(&irradiance, .MalformedMaterial)
			}

			tex, tex_err := texture.init(
				image.width,
				image.height,
				image.pixels,
				.Tiled_4x4,
				.Encoded_Bytes,
			)
			delete(image.pixels)
			if tex_err != .None {
				return {}, fail_ibl(&irradiance, map_authored_error(tex_err))
			}

			irradiance = tex
			have_irradiance = true
		case "specular_mip":
			append(&images, image)
		case:
			delete(image.pixels)
			return {}, fail_ibl(&irradiance, .MalformedMaterial)
		}
	}
	if !have_irradiance || len(images) == 0 {
		return {}, fail_ibl(&irradiance, .MalformedMaterial)
	}

	authored := make([]texture.Authored_Image, len(images))
	defer delete(authored)
	for image, index in images {
		authored[index] = texture.Authored_Image {
			width  = image.width,
			height = image.height,
			pixels = image.pixels,
		}
	}

	specular, specular_err := texture.init_authored(authored, .Tiled_4x4, .Encoded_Bytes)
	if specular_err != .None {
		return {}, fail_ibl(&irradiance, map_authored_error(specular_err))
	}
	defer texture.destroy(&irradiance)
	defer texture.destroy(&specular)

	map_err: texture.Error
	env.irradiance, map_err = texture.environment_map_init(&irradiance)
	if map_err == .None {
		env.specular, map_err = texture.environment_map_init(&specular)
	}
	if map_err != .None {
		ibl_environment_destroy(&env)
		return {}, map_authored_error(map_err)
	}
	return env, .None
}

// Loads an environment manifest; image paths resolve from its directory.
load_ibl_environment :: proc(manifest_path: string) -> (env: Ibl_Environment, err: Asset_Error) {
	contents, read_err := os.read_entire_file(manifest_path, context.allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(contents)
	return load_ibl_environment_buffer(string(contents), filepath.dir(manifest_path))
}

@(private = "file")
fail_ibl :: proc(irradiance: ^texture.Texture2D, err: Asset_Error) -> Asset_Error {
	texture.destroy(irradiance)
	return err
}

// Descriptor: base_color r g b, metallic, roughness, env_specular,
// base_color_texture, metallic_roughness_texture, normal_map_texture,
// ibl_manifest. Texture paths resolve relative to `base_directory`.
load_pbr_material_buffer :: proc(
	source: string,
	base_directory: string,
) -> (
	material: Loaded_Pbr_Material,
	err: Asset_Error,
) {
	material.arena = new(vmem.Arena)
	if arena_err := vmem.arena_init_growing(material.arena); arena_err != nil {
		free(material.arena)
		material.arena = nil
		return {}, .AllocationFailed
	}

	material.arena_owned = true
	material.factors = pbr.material_default()
	if len(source) == 0 {
		loaded_pbr_material_destroy(&material)
		return {}, .MalformedMaterial
	}

	rest := source
	for line, ok := next_text_line(&rest); ok; line, ok = next_text_line(&rest) {
		separator := strings.index_any(line, " \t")
		if separator < 0 {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedMaterial
		}

		key := line[:separator]
		payload := trim_text_line(line[separator + 1:])
		switch key {
		case "base_color":
			channels: [3]f32
			remaining := payload
			for index in 0 ..< 3 {
				if len(remaining) == 0 {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedMaterial
				}

				token_end := strings.index_any(remaining, " \t")
				token := remaining if token_end < 0 else remaining[:token_end]
				value, value_err := pbr.parse_material_float(token)
				if value_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedMaterial
				}

				channels[index] = vmath.saturate(value)
				remaining = "" if token_end < 0 else trim_text_line(remaining[token_end + 1:])
			}
			if len(remaining) != 0 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedMaterial
			}
			material.factors.base_color = {channels[0], channels[1], channels[2]}
		case "metallic", "roughness", "env_specular":
			if len(payload) == 0 || has_material_separator(payload) {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedMaterial
			}

			value, value_err := pbr.parse_material_float(payload)
			if value_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedMaterial
			}
			switch key {
			case "metallic":
				material.factors.metallic = vmath.saturate(value)
			case "roughness":
				material.factors.perceptual_roughness = vmath.saturate(value)
			case:
				material.factors.env_specular_scale = vmath.saturate(value)
			}
		case "base_color_texture",
		     "metallic_roughness_texture",
		     "normal_map_texture",
		     "ibl_manifest":
			if len(payload) == 0 || has_material_separator(payload) {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedMaterial
			}

			path, path_err := resolve_texture_path(base_directory, payload)
			if path_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, path_err
			}

			defer delete(path)
			if key == "ibl_manifest" {
				env, env_err := load_ibl_environment(path)
				if env_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, env_err
				}

				material.environment = env
				material.has_environment = true
				continue
			}

			image, image_err := load_tga(path)
			if image_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, image_err
			}

			defer delete(image.pixels)
			space: texture.Color_Space = key == "base_color_texture" ? .Srgb : .Encoded_Bytes
			tex, tex_err := texture.init(
				image.width,
				image.height,
				image.pixels,
				.Tiled_4x4,
				space,
				vmem.arena_allocator(material.arena),
			)
			if tex_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, map_authored_error(tex_err)
			}
			switch key {
			case "base_color_texture":
				material.base_color_texture = tex
				material.has_base_color_texture = true
			case "metallic_roughness_texture":
				material.metallic_roughness_texture = tex
				material.has_metallic_roughness_texture = true
			case:
				material.normal_map_texture = tex
				material.has_normal_map_texture = true
			}
		case:
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedMaterial
		}
	}
	return material, .None
}

// Loads a `.rmat` file; relative texture paths resolve from its directory.
load_pbr_material :: proc(
	descriptor_path: string,
) -> (
	material: Loaded_Pbr_Material,
	err: Asset_Error,
) {
	data, read_err := os.read_entire_file(descriptor_path, context.allocator)
	if read_err != nil {
		return {}, .FileReadFailed
	}

	defer delete(data)
	directory := filepath.dir(descriptor_path)
	if len(directory) == 0 {
		directory = "."
	}
	return load_pbr_material_buffer(string(data), directory)
}
