package material

import "core:math"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "src:asset"
import environments "src:environment"
import "src:images"
import "src:logs"
import "src:manifest"
import "src:pbr"
import "src:targa"
import "src:texture"
import "src:vmath"

// The colour space each slot's texture must be stored in.
slot_space: [pbr.Texture_Slot]texture.Color_Space = #partial {
	.Base_Color     = .Srgb,
	.Emissive       = .Srgb,
	.Specular_Color = .Srgb,
	.Sheen_Color    = .Srgb,
}

// The name of each slot, for validation messages.
slot_name: [pbr.Texture_Slot]string = {
	.Base_Color            = "base color",
	.Metallic_Roughness    = "metallic-roughness",
	.Normal                = "normal map",
	.Emissive              = "emissive",
	.Occlusion             = "occlusion",
	.Clearcoat             = "clearcoat",
	.Clearcoat_Roughness   = "clearcoat roughness",
	.Specular              = "specular",
	.Specular_Color        = "specular color",
	.Retroreflection       = "retroreflection",
	.Sheen_Color           = "sheen color",
	.Sheen_Roughness       = "sheen roughness",
	.Anisotropy            = "anisotropy",
	.Iridescence           = "iridescence",
	.Iridescence_Thickness = "iridescence thickness",
	.Thickness             = "thickness",
	.Transmission          = "transmission",
}

Loaded :: struct {
	arena:                           ^vmem.Arena,
	arena_owned:                     bool,
	factors:                         pbr.Material,
	textures:                        [pbr.Texture_Slot]texture.Texture,
	present:                         pbr.Texture_Slots,
	environment:                     environments.Ibl,
	has_environment:                 bool,
	// The occlusion map is the metallic-roughness texture, not one of its own.
	occlusion_in_metallic_roughness: bool,
	tiling:                          f32, // repeats across a model, 0 = as its coordinates have it
}

destroy :: proc(material: ^Loaded) {
	if material.arena_owned {
		if material.has_environment {
			environments.destroy_ibl(&material.environment)
		}

		vmem.arena_destroy(material.arena)
		free(material.arena)
		material^ = {}
		return
	}
	for slot in material.present {
		texture.destroy(&material.textures[slot])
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
		return {}, asset.fail(.Material, .AllocationFailed, "no memory arena for the material: %v", arena_err)
	}

	material.arena_owned = true
	material.factors = pbr.material_default()
	if len(source) == 0 {
		destroy(&material)
		return {}, asset.fail(.Material, .MalformedMaterial, "material description is empty")
	}

	rest := source
	for line, ok := manifest.next_line(&rest); ok; line, ok = manifest.next_line(&rest) {
		separator := strings.index_any(line, " \t")
		if separator < 0 {
			destroy(&material)
			return {}, asset.fail(.Material, .MalformedMaterial, "line %q has no value after its key", line)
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
					return {}, asset.fail(.Material, .MalformedMaterial, "base_color %q has %d numbers, 3 are needed", payload, index)
				}

				token_end := strings.index_any(remaining, " \t")
				token := remaining if token_end < 0 else remaining[:token_end]
				value, value_ok := parse_float(token)
				if !value_ok {
					destroy(&material)
					return {}, asset.fail(.Material, .MalformedMaterial, "base_color: %q is not a finite number", token)
				}

				if value < 0 || value > 1 {
					logs.info(
						.Material,
						"base_color: %.3f is outside 0 to 1 and was clamped",
						value,
					)
				}
				channels[index] = vmath.saturate(value)
				remaining = "" if token_end < 0 else manifest.trim_line(remaining[token_end + 1:])
			}
			if len(remaining) != 0 {
				destroy(&material)
				return {}, asset.fail(.Material, .MalformedMaterial, "base_color has %q after its 3 numbers", remaining)
			}
			material.factors.base_color = {channels[0], channels[1], channels[2]}
		case "metallic", "roughness", "env_specular", "clearcoat", "clearcoat_roughness", "tiling":
			if len(payload) == 0 || manifest.has_material_separator(payload) {
				destroy(&material)
				return {}, asset.fail(.Material, .MalformedMaterial, "%s takes exactly one number, found %q", key, payload)
			}

			value, value_ok := parse_float(payload)
			if !value_ok {
				destroy(&material)
				return {}, asset.fail(.Material, .MalformedMaterial, "%s: %q is not a finite number", key, payload)
			}
			if value < 0 || value > 1 && key != "tiling" {
				logs.info(
					.Material,
					"%s: %.3f is outside the allowed range and was clamped",
					key,
					value,
				)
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
				return {}, asset.fail(.Material, .MalformedMaterial, "%s takes exactly one path without spaces, found %q", key, payload)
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
					return {}, asset.fail(.Material, .MalformedMaterial, "a second ibl_manifest, %q, only one is allowed", payload)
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
				logs.debug(
					.Material,
					"in %s %q, %dx%d pixels",
					key,
					path,
					image.width,
					image.height,
				)
				return {}, manifest.map_authored_error(tex_err)
			}
			if !strings.has_suffix(path, ".tga") {
				tex.mag_filter, tex.min_filter = .Linear, .Linear_Mipmap_Linear
			}
			switch key {
			case "base_color_texture":
				if .Base_Color in material.present {
					logs.info(.Material, "%s %q replaces an earlier one", key, payload)
				}

				material.textures[.Base_Color] = tex
				material.present += {.Base_Color}
			case "metallic_roughness_texture", "arm_texture":
				if .Metallic_Roughness in material.present {
					logs.info(.Material, "%s %q replaces an earlier one", key, payload)
				}

				material.textures[.Metallic_Roughness] = tex
				material.present += {.Metallic_Roughness}
				if key == "arm_texture" {
					material.occlusion_in_metallic_roughness = true
					material.factors.occlusion_strength = 1
				}
			case:
				if .Normal in material.present {
					logs.info(.Material, "%s %q replaces an earlier one", key, payload)
				}

				material.textures[.Normal] = tex
				material.present += {.Normal}
			}
		case:
			destroy(&material)
			return {}, asset.fail(.Material, .MalformedMaterial, "unknown key %q in line %q", key, line)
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
		return {}, asset.fail(.Material, .FileNotFound, "cannot read image %q: %v", path, read_err)
	}

	defer delete(data)
	image.pixels, image.width, image.height, err = images.decode(data)
	if err != .None {
		logs.debug(.Material, "in image %q", path)
		return {}, err
	}
	return image, .None
}

// Loads a `.rmat` file; relative texture paths resolve from its directory.
load :: proc(descriptor_path: string) -> (material: Loaded, err: asset.Error) {
	data, read_err := os.read_entire_file(descriptor_path, context.allocator)
	if read_err != nil {
		return {}, asset.fail(.Material, .FileReadFailed, "cannot read material %q: %v", descriptor_path, read_err)
	}

	defer delete(data)
	directory := filepath.dir(descriptor_path)
	if len(directory) == 0 {
		directory = "."
	}

	start := time.tick_now()
	material, err = load_buffer(string(data), directory)
	if err != .None {
		logs.debug(.Material, "in material %q", descriptor_path)
		return material, err
	}
	logs.debug(
		.Material,
		"%q: base color map %v, roughness map %v, normal map %v, environment %v in %.1f ms",
		descriptor_path,
		.Base_Color in material.present,
		.Metallic_Roughness in material.present,
		.Normal in material.present,
		material.has_environment,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return material, .None
}
