package environment

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "src:asset"
import rgbe "src:environment/radiance"
import "src:images"
import "src:logs"
import "src:manifest"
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
// entries, finest to coarsest, a complete halving chain. The images are all TGA, or
// all .hdr, which can hold light brighter than white.
load_buffer :: proc(source: string, base_directory: string) -> (env: Ibl, err: asset.Error) {
	// The irradiance first, then the chain.
	paths := make([dynamic]string, 1)
	defer {
		for path in paths {
			delete(path)
		}
		delete(paths)
	}

	rest := source
	for line, ok := manifest.next_line(&rest); ok; line, ok = manifest.next_line(&rest) {
		key, relative, entry_ok := manifest.next_entry(line)
		if !entry_ok {
			return {}, asset.fail(.Environment, .MalformedMaterial, "line %q has no path after its key", line)
		}

		if len(relative) == 0 || manifest.has_space(relative) {
			return {}, asset.fail(.Environment, .MalformedMaterial, "%s takes exactly one path without spaces, found %q", key, relative)
		}

		path := manifest.resolve_texture_path(base_directory, relative) or_return
		switch {
		case key == "irradiance" && paths[0] == "":
			paths[0] = path
		case key == "specular_mip":
			append(&paths, path)
		case:
			delete(path)
			return {}, asset.fail(.Environment, .MalformedMaterial, "line %q: the key must be irradiance, only once, or specular_mip", line)
		}
	}
	if paths[0] == "" || len(paths) == 1 {
		return {}, asset.fail(.Environment, .MalformedMaterial, "irradiance given: %v, specular_mip lines: %d, one irradiance and at least one specular_mip are needed", paths[0] != "", len(paths) - 1)
	}
	if strings.has_suffix(paths[0], ".hdr") {
		return load_bright(paths[:])
	}
	return load_authored(paths[:])
}

@(private = "file")
load_bright :: proc(paths: []string) -> (env: Ibl, err: asset.Error) {
	images := make([]Float_Image, len(paths))
	defer {
		for image in images {
			delete(image.texels)
		}
		delete(images)
	}
	for path, i in paths {
		data, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			return {}, asset.fail(.Environment, .FileNotFound, "cannot read %q: %v", path, read_err)
		}

		defer delete(data)
		pixels, width, height, hdr_err := rgbe.load(data)
		if hdr_err != .None {
			logs.debug(.Environment, "in %q", path)
			return {}, hdr_err
		}
		defer delete(pixels)

		// From the second level on, half of the one before; the last is 1x1.
		size := images[i - 1].width / 2 if i > 1 else width
		if width != height || width != size || i > 0 && (width == 1) != (i == len(paths) - 1) {
			return {}, asset.fail(.Environment, .MalformedMaterial, "%q (image %d of %d) is %dx%d, expected %dx%d, halving down to 1x1 only at the last", path, i + 1, len(paths), width, height, size, size)
		}

		texels, alloc_err := make([][4]f32, len(pixels))
		if alloc_err != nil {
			return {}, asset.fail(.Environment, .AllocationFailed, "no memory for %dx%d texels of %q: %v", width, height, path, alloc_err)
		}
		for pixel, k in pixels {
			texels[k].rgb = pixel
		}
		images[i] = {width, height, texels}
	}

	env.irradiance = init_floats(images[:1]) or_return
	env.specular, err = init_floats(images[1:])
	if err != .None {
		destroy_ibl(&env)
	}
	return env, err
}

@(private = "file")
release_images :: proc(held: ^[dynamic]images.Image) {
	for image in held^ {
		delete(image.pixels)
	}
	delete(held^)
}

@(private = "file")
load_authored :: proc(paths: []string) -> (env: Ibl, err: asset.Error) {
	irradiance: texture.Texture
	held: [dynamic]images.Image
	defer release_images(&held)
	for path, i in paths {
		image, image_err := images.load_tga(path)
		if image_err != .None {
			return {}, fail_load(&irradiance, image_err)
		}
		if i > 0 {
			append(&held, image)
			continue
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
			logs.debug(
				.Environment,
				"in irradiance %q, %dx%d pixels",
				path,
				image.width,
				image.height,
			)
			return {}, texture.asset_error(tex_err)
		}
		irradiance = tex
	}

	authored := make([]texture.Authored_Image, len(held))
	defer delete(authored)
	for image, index in held {
		authored[index] = texture.Authored_Image {
			width  = image.width,
			height = image.height,
			pixels = image.pixels,
		}
	}

	specular, specular_err := texture.init_authored(authored, .Tiled_4x4, .Encoded_Bytes)
	if specular_err != .None {
		logs.debug(
			.Environment,
			"in the specular chain of %d images, the first %q",
			len(held),
			paths[1],
		)
		return {}, fail_load(&irradiance, texture.asset_error(specular_err))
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
		return {}, texture.asset_error(map_err)
	}
	return env, .None
}

// Loads an environment manifest; image paths resolve from its directory.
load :: proc(manifest_path: string) -> (env: Ibl, err: asset.Error) {
	contents, read_err := os.read_entire_file(manifest_path, context.allocator)
	if read_err != nil {
		return {}, asset.fail(.Environment, .FileNotFound, "cannot read environment %q: %v", manifest_path, read_err)
	}

	defer delete(contents)
	start := time.tick_now()
	env, err = load_buffer(string(contents), filepath.dir(manifest_path))
	if err != .None {
		logs.debug(.Environment, "in environment %q", manifest_path)
		return env, err
	}

	logs.debug(
		.Environment,
		"%q: irradiance %.0f texels wide, specular %.0f with %d levels in %.1f ms",
		manifest_path,
		env.irradiance.levels[0].width,
		env.specular.levels[0].width,
		len(env.specular.levels),
		time.duration_milliseconds(time.tick_since(start)),
	)
	return env, .None
}

@(private = "file")
fail_load :: proc(irradiance: ^texture.Texture, err: asset.Error) -> asset.Error {
	texture.destroy(irradiance)
	return err
}
