package envmap

// The bundled octahedral radiance environment for PBR image-based lighting: the
// raw source map, a 16x16 cosine-convolved irradiance map, a 64..1
// GGX-prefiltered specular mip chain and the pbr_env.ibl manifest listing them.
// The committed bytes are the runtime artifact. All math is f64 on purpose.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import environments "src:environment"
import "src:tools/output"

@(private = "file")
Vec3d :: [3]f64

@(private = "file")
ENV_SIZE :: 64

@(private = "file")
IRRADIANCE_SIZE :: 16

@(private = "file", rodata)
SPECULAR_SIZES := [?]int{64, 32, 16, 8, 4, 2, 1}

@(private = "file")
SUN :: Vec3d{0.0, 0.6, 0.8}

@(private = "file")
ZENITH :: Vec3d{0.22, 0.32, 0.48}

@(private = "file")
HORIZON :: Vec3d{0.50, 0.55, 0.60}

@(private = "file")
GROUND :: Vec3d{0.07, 0.07, 0.09}


generate :: proc(dir: string) -> bool {
	output.make_output_dir(dir) or_return
	write_env_level(output.output_path(dir, "pbr_env.tga"), ENV_SIZE, -1) or_return
	irradiance := output.output_path(dir, "pbr_env_irradiance.tga")
	write_env_level(irradiance, IRRADIANCE_SIZE, -1, diffuse = true) or_return

	fmt.printfln("wrote %s (%dx%d)", irradiance, IRRADIANCE_SIZE, IRRADIANCE_SIZE)
	manifest := strings.builder_make(context.temp_allocator)
	strings.write_string(&manifest, "# Prepared octahedral image-based-lighting maps.\n")
	strings.write_string(&manifest, "irradiance pbr_env_irradiance.tga\n")
	for size, level in SPECULAR_SIZES {
		roughness := f64(level) / f64(len(SPECULAR_SIZES) - 1)
		name := fmt.tprintf("pbr_env_specular_%d.tga", level)
		write_env_level(output.output_path(dir, name), size, roughness) or_return
		fmt.sbprintfln(&manifest, "specular_mip %s", name)
		fmt.printfln("wrote %s (%dx%d, roughness=%.3f)", name, size, size, roughness)
	}

	path := output.output_path(dir, "pbr_env.ibl")
	output.write_file(path, manifest.buf[:]) or_return
	fmt.printfln("wrote %s", path)
	return true
}

// One square map. A negative roughness means the unfiltered radiance, or the
// irradiance when `diffuse` is set.
@(private = "file")
write_env_level :: proc(path: string, size: int, roughness: f64, diffuse := false) -> bool {
	pixels := make([][4]u8, size * size, context.temp_allocator)
	for row in 0 ..< size {
		v := (f64(row) + 0.5) / f64(size)
		for column in 0 ..< size {
			u := (f64(column) + 0.5) / f64(size)
			direction := environments.inverse_octahedral(u, v)
			color: Vec3d
			switch {
			case diffuse:
				color = environments.diffuse_irradiance(direction, sample_source, nil)
			case roughness >= 0:
				color = environments.prefiltered_specular(direction, roughness, sample_source, nil)
			case:
				color = radiance(direction)
			}
			pixels[row * size + column] = {
				output.unorm_byte(color.b),
				output.unorm_byte(color.g),
				output.unorm_byte(color.r),
				255,
			}
		}
	}
	return output.write_tga(path, size, pixels)
}

// Sky gradient above the horizon, ground below, plus the sun disk and glow.
@(private = "file")
radiance :: proc(direction: Vec3d) -> Vec3d {
	y := direction.y
	sun_dot := max(0.0, linalg.dot(direction, SUN))
	base: Vec3d
	if y >= 0 {
		sky := math.pow(y, 0.6)
		base = HORIZON + (ZENITH - HORIZON) * sky
	} else {
		ground := min(1.0, -y * 2.0)
		base = HORIZON + (GROUND - HORIZON) * ground
	}

	disk: f64 = 1.0 if sun_dot >= 0.99863 else 0.0
	glow := math.pow(sun_dot, 350.0) * 0.8
	return {
		min(1.0, base.r + disk + glow),
		min(1.0, base.g + disk + glow),
		min(1.0, base.b + disk + glow),
	}
}

// Radiance at the source map texel that `direction` falls in.
@(private = "file")
sample_source :: proc(_: rawptr, direction: Vec3d, _: f64) -> Vec3d {
	u, v := environments.octahedral_uv(direction)
	x := clamp(int(u * ENV_SIZE), 0, ENV_SIZE - 1)
	y := clamp(int(v * ENV_SIZE), 0, ENV_SIZE - 1)
	u, v = (f64(x) + 0.5) / ENV_SIZE, (f64(y) + 0.5) / ENV_SIZE
	return radiance(environments.inverse_octahedral(u, v))
}
