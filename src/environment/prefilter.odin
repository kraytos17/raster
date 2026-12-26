package environment

// Convolution of a surrounding's radiance into the irradiance and prefiltered
// specular values that light a surface, and the octahedral mapping the maps of
// them use. All math is f64, so that the bundled maps come out the same on every
// build.

import "base:intrinsics"
import "core:math"
import "core:math/linalg"

DIFFUSE_SAMPLES :: 96
SPECULAR_SAMPLES :: 64

// Radiance arriving along `direction`. `cone` is the solid angle the sample
// stands for, so that a source with detail can average over it.
Radiance_Proc :: #type proc(data: rawptr, direction: [3]f64, cone: f64) -> [3]f64

normalize_or_zero :: proc(v: [3]f64) -> [3]f64 {
	length := math.sqrt(linalg.dot(v, v))
	return {} if length == 0 else v / length
}

// Folds the lower hemisphere of the octahedron over the upper one.
@(private = "file")
octahedron_fold :: proc(x, y: f64) -> (f64, f64) {
	sx: f64 = 1.0 if x >= 0 else -1.0
	sy: f64 = 1.0 if y >= 0 else -1.0
	return (1.0 - abs(y)) * sx, (1.0 - abs(x)) * sy
}

// Unit direction of the octahedral map at `u`, `v`.
inverse_octahedral :: proc(u, v: f64) -> [3]f64 {
	x := u * 2.0 - 1.0
	y := v * 2.0 - 1.0
	z := 1.0 - abs(x) - abs(y)
	if z < 0 {
		x, y = octahedron_fold(x, y)
	}
	return normalize_or_zero({x, y, z})
}

octahedral_uv :: proc(direction: [3]f64) -> (u, v: f64) {
	n := normalize_or_zero(direction)
	n /= abs(n.x) + abs(n.y) + abs(n.z)
	x, y := n.x, n.y
	if n.z < 0 {
		x, y = octahedron_fold(x, y)
	}
	return x * 0.5 + 0.5, y * 0.5 + 0.5
}

@(private = "file")
hammersley :: proc(index, count: int) -> (f64, f64) {
	// The second coordinate is the base-2 radical inverse of the index.
	inverse := f64(intrinsics.reverse_bits(u32(index))) * 2.3283064365386963e-10
	return (f64(index) + 0.5) / f64(count), inverse
}

// Rotates `local` from the frame whose z axis is `normal`.
@(private = "file")
local_to_world :: proc(normal, local: [3]f64) -> [3]f64 {
	helper := [3]f64{0, 0, 1} if abs(normal.z) < 0.999 else [3]f64{0, 1, 0}
	tangent := normalize_or_zero(linalg.cross(helper, normal))
	bitangent := linalg.cross(normal, tangent)
	return normalize_or_zero(tangent * local.x + bitangent * local.y + normal * local.z)
}

// E/pi by cosine-weighted hemisphere sampling: under that PDF the Lambertian
// irradiance divided by pi is the mean radiance.
diffuse_irradiance :: proc(direction: [3]f64, radiance: Radiance_Proc, data: rawptr) -> [3]f64 {
	accumulated: [3]f64
	for index in 0 ..< DIFFUSE_SAMPLES {
		xi_x, xi_y := hammersley(index, DIFFUSE_SAMPLES)
		radius := math.sqrt(xi_x)
		phi := 2.0 * math.PI * xi_y
		local := [3]f64{radius * math.cos(phi), radius * math.sin(phi), math.sqrt(1.0 - xi_x)}
		cone := math.PI / (DIFFUSE_SAMPLES * max(local.z, 1e-3))
		accumulated += radiance(data, local_to_world(direction, local), cone)
	}
	return accumulated / DIFFUSE_SAMPLES
}

// GGX importance sampling with the split-sum convention V = N = R.
prefiltered_specular :: proc(
	reflection: [3]f64,
	roughness: f64,
	radiance: Radiance_Proc,
	data: rawptr,
) -> [3]f64 {
	if roughness <= 0 {
		return radiance(data, reflection, 0)
	}

	accumulated: [3]f64
	total_weight: f64
	normal := normalize_or_zero(reflection)
	alpha := roughness * roughness
	alpha2 := alpha * alpha
	for index in 0 ..< SPECULAR_SAMPLES {
		xi_x, xi_y := hammersley(index, SPECULAR_SAMPLES)
		phi := 2.0 * math.PI * xi_x
		cos_theta := math.sqrt((1.0 - xi_y) / (1.0 + (alpha2 - 1.0) * xi_y))
		sin_theta := math.sqrt(max(0.0, 1.0 - cos_theta * cos_theta))
		local := [3]f64{sin_theta * math.cos(phi), sin_theta * math.sin(phi), cos_theta}
		half := local_to_world(normal, local)
		view_half := max(0.0, linalg.dot(normal, half))
		light := normalize_or_zero(2.0 * view_half * half - normal)
		weight := max(0.0, linalg.dot(normal, light))
		if weight == 0 {
			continue
		}

		// The density of the light direction is D / 4 when V = N.
		spread := cos_theta * cos_theta * (alpha2 - 1.0) + 1.0
		density := alpha2 / (4.0 * math.PI * spread * spread)
		cone := 1.0 / (SPECULAR_SAMPLES * max(density, 1e-6))
		accumulated += radiance(data, light, cone) * weight
		total_weight += weight
	}
	return {} if total_weight == 0 else accumulated / total_weight
}
