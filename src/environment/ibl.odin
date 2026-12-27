package environment

import "core:os"
import "core:path/filepath"
import "core:strings"
import "src:asset"
import "src:manifest"
import "src:targa"
import "src:texture"

Ibl :: struct {
	irradiance: Map, // cosine-convolved, divided by pi
	specular:   Map, // GGX-prefiltered mip chain, roughness 0..1
	// The surroundings as they are seen, sharper than `specular`. Empty unless
	// the maps came from a panorama.
	backdrop:   Picture,
	// How far all of it is turned about the vertical. Zero for not at all.
	turn:       Turn,
	glow:       Glow, // of the sun in `backdrop`
	daylight:   Daylight,
}

destroy_ibl :: proc(env: ^Ibl) {
	daylight_destroy(env)
	destroy(&env.irradiance)
	destroy(&env.specular)
	picture_destroy(&env.backdrop)
}

// Manifest: `irradiance path` (exactly once) and one or more `specular_mip path`
// entries, finest to coarsest, each a complete halving chain of TGA images.
load_buffer :: proc(source: string, base_directory: string) -> (env: Ibl, err: asset.Error) {
	irradiance: texture.Texture
	have_irradiance := false
	images: [dynamic]targa.Image
	defer manifest.release_images(&images)

	rest := source
	for line, ok := manifest.next_line(&rest); ok; line, ok = manifest.next_line(&rest) {
		separator := strings.index_any(line, " \t")
		if separator < 0 {
			return {}, fail_load(&irradiance, .MalformedMaterial)
		}

		key := line[:separator]
		relative := manifest.trim_line(line[separator + 1:])
		if len(relative) == 0 || manifest.has_material_separator(relative) {
			return {}, fail_load(&irradiance, .MalformedMaterial)
		}

		path, path_err := manifest.resolve_texture_path(base_directory, relative)
		if path_err != .None {
			return {}, fail_load(&irradiance, path_err)
		}

		image, image_err := targa.load(path)
		delete(path)
		if image_err != .None {
			return {}, fail_load(&irradiance, image_err)
		}
		switch key {
		case "irradiance":
			if have_irradiance {
				delete(image.pixels)
				return {}, fail_load(&irradiance, .MalformedMaterial)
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
				return {}, fail_load(&irradiance, manifest.map_authored_error(tex_err))
			}

			irradiance = tex
			have_irradiance = true
		case "specular_mip":
			append(&images, image)
		case:
			delete(image.pixels)
			return {}, fail_load(&irradiance, .MalformedMaterial)
		}
	}
	if !have_irradiance || len(images) == 0 {
		return {}, fail_load(&irradiance, .MalformedMaterial)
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
		return {}, fail_load(&irradiance, manifest.map_authored_error(specular_err))
	}
	defer texture.destroy(&irradiance)
	defer texture.destroy(&specular)

	map_err: texture.Error
	env.irradiance, map_err = init(&irradiance)
	if map_err == .None {
		env.specular, map_err = init(&specular)
	}
	if map_err != .None {
		destroy_ibl(&env)
		return {}, manifest.map_authored_error(map_err)
	}
	return env, .None
}

// Loads an environment manifest; image paths resolve from its directory.
load :: proc(manifest_path: string) -> (env: Ibl, err: asset.Error) {
	contents, read_err := os.read_entire_file(manifest_path, context.allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(contents)
	return load_buffer(string(contents), filepath.dir(manifest_path))
}

@(private = "file")
fail_load :: proc(irradiance: ^texture.Texture, err: asset.Error) -> asset.Error {
	texture.destroy(irradiance)
	return err
}
