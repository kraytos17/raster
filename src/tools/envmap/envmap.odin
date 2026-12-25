package envmap

// The bundled octahedral radiance environment for PBR image-based lighting: the
// raw source map, a 16x16 cosine-convolved irradiance map, a 64..1
// GGX-prefiltered specular mip chain and the pbr_env.ibl manifest listing them.
// The committed bytes are the runtime artifact. All math is f64 on purpose.

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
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
DIFFUSE_SAMPLES :: 96

@(private = "file")
SPECULAR_SAMPLES :: 64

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
			direction := inverse_octahedral(u, v)
			color: Vec3d
			switch {
			case diffuse:
				color = diffuse_irradiance(direction)
			case roughness >= 0:
				color = prefiltered_specular(direction, roughness)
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

@(private = "file")
normalize_or_zero :: proc(v: Vec3d) -> Vec3d {
	length := math.sqrt(linalg.dot(v, v))
	return {} if length == 0 else v / length
}

// Folds the lower hemisphere of the octahedron over the upper one.
@(private = "file")
octahedral_fold :: proc(x, y: f64) -> (f64, f64) {
	sx: f64 = 1.0 if x >= 0 else -1.0
	sy: f64 = 1.0 if y >= 0 else -1.0
	return (1.0 - abs(y)) * sx, (1.0 - abs(x)) * sy
}

// Unit direction of the octahedral map at `u`, `v`.
@(private = "file")
inverse_octahedral :: proc(u, v: f64) -> Vec3d {
	x := u * 2.0 - 1.0
	y := v * 2.0 - 1.0
	z := 1.0 - abs(x) - abs(y)
	if z < 0 {
		x, y = octahedral_fold(x, y)
	}
	return normalize_or_zero({x, y, z})
}

@(private = "file")
octahedral_uv :: proc(direction: Vec3d) -> (u, v: f64) {
	n := normalize_or_zero(direction)
	n /= abs(n.x) + abs(n.y) + abs(n.z)
	x, y := n.x, n.y
	if n.z < 0 {
		x, y = octahedral_fold(x, y)
	}
	return x * 0.5 + 0.5, y * 0.5 + 0.5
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
sample_source :: proc(direction: Vec3d) -> Vec3d {
	u, v := octahedral_uv(direction)
	x := clamp(int(u * ENV_SIZE), 0, ENV_SIZE - 1)
	y := clamp(int(v * ENV_SIZE), 0, ENV_SIZE - 1)
	return radiance(inverse_octahedral((f64(x) + 0.5) / ENV_SIZE, (f64(y) + 0.5) / ENV_SIZE))
}

@(private = "file")
hammersley :: proc(index, count: int) -> (f64, f64) {
	// The second coordinate is the base-2 radical inverse of the index.
	inverse := f64(intrinsics.reverse_bits(u32(index))) * 2.3283064365386963e-10
	return (f64(index) + 0.5) / f64(count), inverse
}

// Rotates `local` from the frame whose z axis is `normal`.
@(private = "file")
local_to_world :: proc(normal, local: Vec3d) -> Vec3d {
	helper := Vec3d{0, 0, 1} if abs(normal.z) < 0.999 else Vec3d{0, 1, 0}
	tangent := normalize_or_zero(linalg.cross(helper, normal))
	bitangent := linalg.cross(normal, tangent)
	return normalize_or_zero(tangent * local.x + bitangent * local.y + normal * local.z)
}

// E/pi by cosine-weighted hemisphere sampling: under that PDF the Lambertian
// irradiance divided by pi is the mean radiance.
@(private = "file")
diffuse_irradiance :: proc(direction: Vec3d) -> Vec3d {
	accumulated: Vec3d
	for index in 0 ..< DIFFUSE_SAMPLES {
		xi_x, xi_y := hammersley(index, DIFFUSE_SAMPLES)
		radius := math.sqrt(xi_x)
		phi := 2.0 * math.PI * xi_y
		local := Vec3d{radius * math.cos(phi), radius * math.sin(phi), math.sqrt(1.0 - xi_x)}
		accumulated += sample_source(local_to_world(direction, local))
	}
	return accumulated / DIFFUSE_SAMPLES
}

// GGX importance sampling with the split-sum convention V = N = R.
@(private = "file")
prefiltered_specular :: proc(reflection: Vec3d, roughness: f64) -> Vec3d {
	if roughness <= 0 {
		return sample_source(reflection)
	}

	accumulated: Vec3d
	total_weight: f64
	normal := normalize_or_zero(reflection)
	alpha := roughness * roughness
	alpha2 := alpha * alpha
	for index in 0 ..< SPECULAR_SAMPLES {
		xi_x, xi_y := hammersley(index, SPECULAR_SAMPLES)
		phi := 2.0 * math.PI * xi_x
		cos_theta := math.sqrt((1.0 - xi_y) / (1.0 + (alpha2 - 1.0) * xi_y))
		sin_theta := math.sqrt(max(0.0, 1.0 - cos_theta * cos_theta))
		local := Vec3d{sin_theta * math.cos(phi), sin_theta * math.sin(phi), cos_theta}
		half := local_to_world(normal, local)
		view_half := max(0.0, linalg.dot(normal, half))
		light := normalize_or_zero(2.0 * view_half * half - normal)
		weight := max(0.0, linalg.dot(normal, light))
		if weight == 0 {
			continue
		}

		accumulated += sample_source(light) * weight
		total_weight += weight
	}
	return {} if total_weight == 0 else accumulated / total_weight
}
