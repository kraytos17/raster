package material

import "core:math"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "src:asset"
import environments "src:environment"
import "src:images"
import "src:manifest"
import "src:pbr"
import "src:targa"
import "src:texture"
import "src:vmath"

Loaded :: struct {
	arena:                             ^vmem.Arena,
	arena_owned:                       bool,
	factors:                           pbr.Material,
	base_color_texture:                texture.Texture,
	metallic_roughness_texture:        texture.Texture,
	normal_map_texture:                texture.Texture,
	emissive_texture:                  texture.Texture,
	occlusion_texture:                 texture.Texture,
	clearcoat_texture:                 texture.Texture,
	clearcoat_roughness_texture:       texture.Texture,
	specular_texture:                  texture.Texture,
	specular_color_texture:            texture.Texture,
	sheen_color_texture:               texture.Texture,
	sheen_roughness_texture:           texture.Texture,
	anisotropy_texture:                texture.Texture,
	transmission_texture:              texture.Texture,
	iridescence_texture:               texture.Texture,
	iridescence_thickness_texture:     texture.Texture,
	thickness_texture:                 texture.Texture,
	environment:                       environments.Ibl,
	has_base_color_texture:            bool,
	has_metallic_roughness_texture:    bool,
	has_normal_map_texture:            bool,
	has_emissive_texture:              bool,
	has_occlusion_texture:             bool,
	// The occlusion map is the metallic-roughness texture, not one of its own.
	occlusion_in_metallic_roughness:   bool,
	tiling:                            f32, // repeats across a model, 0 = as its coordinates have it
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
	has_thickness_texture:             bool,
	has_environment:                   bool,
}

destroy :: proc(material: ^Loaded) {
	if material.arena_owned {
		if material.has_environment {
			environments.destroy_ibl(&material.environment)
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
	if material.has_thickness_texture {
		texture.destroy(&material.thickness_texture)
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
		environments.destroy_ibl(&material.environment)
	}
	material^ = {}
}

// A finite number.
@(private = "file")
parse_float :: proc(token: string) -> (value: f32, ok: bool) {
	value = strconv.parse_f32(token) or_return
	return value, !math.is_nan(value) && !math.is_inf(value)
}

// Descriptor: base_color r g b, metallic, roughness, env_specular,
// clearcoat, clearcoat_roughness, tiling, base_color_texture,
// metallic_roughness_texture, arm_texture (occlusion, roughness and metalness in one),
// normal_map_texture, ibl_manifest. Texture paths resolve relative to `base_directory`.
load_buffer :: proc(
	source: string,
	base_directory: string,
) -> (
	material: Loaded,
	err: asset.Error,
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
		destroy(&material)
		return {}, .MalformedMaterial
	}

	rest := source
	for line, ok := manifest.next_line(&rest); ok; line, ok = manifest.next_line(&rest) {
		separator := strings.index_any(line, " \t")
		if separator < 0 {
			destroy(&material)
			return {}, .MalformedMaterial
		}

		key := line[:separator]
		payload := manifest.trim_line(line[separator + 1:])
		switch key {
		case "base_color":
			channels: [3]f32
			remaining := payload
			for index in 0 ..< 3 {
				if len(remaining) == 0 {
					destroy(&material)
					return {}, .MalformedMaterial
				}

				token_end := strings.index_any(remaining, " \t")
				token := remaining if token_end < 0 else remaining[:token_end]
				value, value_ok := parse_float(token)
				if !value_ok {
					destroy(&material)
					return {}, .MalformedMaterial
				}

				channels[index] = vmath.saturate(value)
				remaining = "" if token_end < 0 else manifest.trim_line(remaining[token_end + 1:])
			}
			if len(remaining) != 0 {
				destroy(&material)
				return {}, .MalformedMaterial
			}
			material.factors.base_color = {channels[0], channels[1], channels[2]}
		case "metallic", "roughness", "env_specular", "clearcoat", "clearcoat_roughness", "tiling":
			if len(payload) == 0 || manifest.has_material_separator(payload) {
				destroy(&material)
				return {}, .MalformedMaterial
			}

			value, value_ok := parse_float(payload)
			if !value_ok {
				destroy(&material)
				return {}, .MalformedMaterial
			}
			switch key {
			case "metallic":
				material.factors.metallic = vmath.saturate(value)
			case "roughness":
				material.factors.perceptual_roughness = vmath.saturate(value)
			case "clearcoat":
				material.factors.clearcoat = vmath.saturate(value)
			case "clearcoat_roughness":
				material.factors.clearcoat_roughness = vmath.saturate(value)
			case "tiling":
				material.tiling = max(value, 0)
			case:
				material.factors.env_specular_scale = vmath.saturate(value)
			}
		case "base_color_texture",
		     "metallic_roughness_texture",
		     "arm_texture",
		     "normal_map_texture",
		     "ibl_manifest":
			if len(payload) == 0 || manifest.has_material_separator(payload) {
				destroy(&material)
				return {}, .MalformedMaterial
			}

			path, path_err := manifest.resolve_texture_path(base_directory, payload)
			if path_err != .None {
				destroy(&material)
				return {}, path_err
			}

			defer delete(path)
			if key == "ibl_manifest" {
				if material.has_environment {
					destroy(&material)
					return {}, .MalformedMaterial
				}

				env, env_err := environments.load(path)
				if env_err != .None {
					destroy(&material)
					return {}, env_err
				}

				material.environment = env
				material.has_environment = true
				continue
			}

			image, image_err := load_image(path)
			if image_err != .None {
				destroy(&material)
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
				destroy(&material)
				return {}, manifest.map_authored_error(tex_err)
			}
			if !strings.has_suffix(path, ".tga") {
				tex.mag_filter, tex.min_filter = .Linear, .Linear_Mipmap_Linear
			}
			switch key {
			case "base_color_texture":
				material.base_color_texture = tex
				material.has_base_color_texture = true
			case "metallic_roughness_texture", "arm_texture":
				material.metallic_roughness_texture = tex
				material.has_metallic_roughness_texture = true
				if key == "arm_texture" {
					material.occlusion_in_metallic_roughness = true
					material.factors.occlusion_strength = 1
				}
			case:
				material.normal_map_texture = tex
				material.has_normal_map_texture = true
			}
		case:
			destroy(&material)
			return {}, .MalformedMaterial
		}
	}
	return material, .None
}

@(private = "file")
load_image :: proc(path: string) -> (image: targa.Image, err: asset.Error) {
	if strings.has_suffix(path, ".tga") {
		return targa.load(path)
	}

	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(data)
	image.pixels, image.width, image.height = images.decode(data) or_return
	return image, .None
}

// Loads a `.rmat` file; relative texture paths resolve from its directory.
load :: proc(descriptor_path: string) -> (material: Loaded, err: asset.Error) {
	data, read_err := os.read_entire_file(descriptor_path, context.allocator)
	if read_err != nil {
		return {}, .FileReadFailed
	}

	defer delete(data)
	directory := filepath.dir(descriptor_path)
	if len(directory) == 0 {
		directory = "."
	}
	return load_buffer(string(data), directory)
}
