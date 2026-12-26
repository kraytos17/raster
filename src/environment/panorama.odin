package environment

// Lighting and backdrop maps made from an equirectangular 360 degree picture:
// its middle column looks along -Z, its right half turns toward +X and its top
// row is straight up.

import "core:math"
import "src:asset"
import "src:vmath"

// Sides of the octahedral maps made from a panorama.
@(private = "file")
SOURCE_SIZE :: 256

@(private = "file")
IRRADIANCE_SIZE :: 16

@(private = "file")
SPECULAR_SIZE :: 128

@(private = "file")
BACKDROP_SIZE :: 1024

// Brightest value that lights a surface: a sun's thousands would turn into
// sparkles.
@(private = "file")
LIGHT_MAX :: 16

// The mean brightness, in the geometric sense, that exposure 1 brings a
// panorama to.
@(private = "file")
EXPOSED_MEAN :: 0.35

// How far above the mean the brightest spot has to be to count as a sun.
@(private = "file")
SUN_CONTRAST :: 10

@(private = "file")
Panorama :: struct {
	pixels:        [][3]f32,
	width, height: int,
	scale:         f32, // exposure
}

// Builds the maps for `pixels`, linear R,G,B of a `width` x `height` panorama.
// `sun` is the unit direction of its brightest spot, if that stands out.
from_panorama :: proc(
	pixels: [][3]f32,
	width, height: int,
	exposure: f32,
	allocator := context.allocator,
) -> (
	env: Ibl,
	sun: vmath.Vec3,
	has_sun: bool,
	err: asset.Error,
) {
	assert(len(pixels) == width * height && width > 0 && height > 0)
	panorama := Panorama {
		pixels,
		width,
		height,
		exposure * EXPOSED_MEAN / log_average(pixels, width),
	}

	// The source the convolutions read: unclamped first, to find the sun.
	source := octahedral_image(&panorama, SOURCE_SIZE, 4) or_return
	defer delete(source.texels)
	sun, has_sun = find_sun(source)
	for &texel in source.texels {
		for c in 0 ..< 3 {
			texel[c] = min(texel[c], LIGHT_MAX)
		}
	}

	mips: [9]Float_Image // 256 down to 1
	mips[0] = source
	defer for mip in mips[1:] {
		delete(mip.texels)
	}
	for i in 1 ..< len(mips) {
		mips[i] = halve_image(mips[i - 1]) or_return
	}

	filtered := init_floats(mips[:], context.temp_allocator) or_return
	irradiance := alloc_image(IRRADIANCE_SIZE) or_return
	defer delete(irradiance.texels)
	for &texel, i in irradiance.texels {
		direction := texel_direction(i, IRRADIANCE_SIZE)
		texel = texel_from(diffuse_irradiance(direction, filtered_radiance, &filtered))
	}

	specular: [8]Float_Image // 128 down to 1
	defer for level in specular {
		delete(level.texels)
	}
	for &level, i in specular {
		size := SPECULAR_SIZE >> uint(i)
		level = alloc_image(size) or_return
		roughness := f64(i) / f64(len(specular) - 1)
		// The finest level is the source itself, at its own resolution.
		for &texel, k in level.texels {
			direction := texel_direction(k, size)
			if i == 0 {
				cone := 4 * math.PI / f64(size * size)
				texel = texel_from(filtered_radiance(&filtered, direction, cone))
			} else {
				texel = texel_from(
					prefiltered_specular(direction, roughness, filtered_radiance, &filtered),
				)
			}
		}
	}

	backdrop := octahedral_image(&panorama, BACKDROP_SIZE, 1) or_return
	defer delete(backdrop.texels)

	env.irradiance = init_floats({irradiance}, allocator) or_return
	env.specular, err = init_floats(specular[:], allocator)
	if err == .None {
		env.backdrop, err = init_floats({backdrop}, allocator)
	}
	if err != .None {
		destroy_ibl(&env)
	}
	return env, sun, has_sun, err
}

// Geometric mean of the brightness over the sphere.
@(private = "file")
log_average :: proc(pixels: [][3]f32, width: int) -> f32 {
	height := len(pixels) / width
	sum, weight: f64
	for y in 0 ..< height {
		// Rows near the poles cover less of the sphere.
		area := math.sin((f64(y) + 0.5) / f64(height) * math.PI)
		row: f64
		for x in 0 ..< width {
			row += math.ln(f64(max(luminance(pixels[y * width + x]), 1e-4)))
		}

		sum += row * area
		weight += area * f64(width)
	}
	return f32(math.exp(sum / weight))
}

@(private = "file")
luminance :: proc(c: [3]f32) -> f32 {
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
}

// The exposed panorama along `direction`, bilinear.
@(private = "file")
sample_panorama :: proc(p: ^Panorama, direction: [3]f64) -> [3]f32 {
	u := math.atan2(direction.x, -direction.z) / math.TAU + 0.5
	v := math.acos(clamp(direction.y, -1, 1)) / math.PI
	x, y := f32(u) * f32(p.width) - 0.5, f32(v) * f32(p.height) - 0.5
	x0, y0 := int(math.floor(x)), int(math.floor(y))
	fx, fy := x - f32(x0), y - f32(y0)
	// The picture wraps around; its top and bottom rows do not.
	left, right := x0 %% p.width, (x0 + 1) %% p.width
	top, bottom := clamp(y0, 0, p.height - 1), clamp(y0 + 1, 0, p.height - 1)
	a := math.lerp(p.pixels[top * p.width + left], p.pixels[top * p.width + right], fx)
	b := math.lerp(p.pixels[bottom * p.width + left], p.pixels[bottom * p.width + right], fx)
	return (a + (b - a) * fy) * p.scale
}

@(private = "file")
alloc_image :: proc(size: int) -> (image: Float_Image, err: asset.Error) {
	texels, alloc_err := make([][4]f32, size * size)
	if alloc_err != nil {
		return {}, .AllocationFailed
	}
	return {size, size, texels}, .None
}

@(private = "file")
texel_direction :: proc(index, size: int) -> [3]f64 {
	u := (f64(index % size) + 0.5) / f64(size)
	v := (f64(index / size) + 0.5) / f64(size)
	return inverse_octahedral(u, v)
}

@(private = "file")
texel_from :: proc(c: [3]f64) -> [4]f32 {
	return {f32(c.r), f32(c.g), f32(c.b), 0}
}

// The panorama as an octahedral map, each texel the mean of `taps` x `taps`
// samples, so that a small sun is not missed.
@(private = "file")
octahedral_image :: proc(p: ^Panorama, size, taps: int) -> (image: Float_Image, err: asset.Error) {
	image = alloc_image(size) or_return
	for &texel, i in image.texels {
		sum: [3]f32
		for ty in 0 ..< taps {
			for tx in 0 ..< taps {
				u := (f64(i % size) + (f64(tx) + 0.5) / f64(taps)) / f64(size)
				v := (f64(i / size) + (f64(ty) + 0.5) / f64(taps)) / f64(size)
				sum += sample_panorama(p, inverse_octahedral(u, v))
			}
		}

		sum /= f32(taps * taps)
		texel = {sum.r, sum.g, sum.b, 0}
	}
	return image, .None
}

@(private = "file")
halve_image :: proc(image: Float_Image) -> (half: Float_Image, err: asset.Error) {
	half = alloc_image(image.width / 2) or_return
	for &texel, i in half.texels {
		x, y := i % half.width * 2, i / half.width * 2
		row := y * image.width + x
		texel =
			(image.texels[row] +
				image.texels[row + 1] +
				image.texels[row + image.width] +
				image.texels[row + image.width + 1]) *
			0.25
	}
	return half, .None
}

// Radiance_Proc over the source mips: the level whose texels match the cone.
@(private = "file")
filtered_radiance :: proc(data: rawptr, direction: [3]f64, cone: f64) -> [3]f64 {
	texel := 4 * math.PI / f64(SOURCE_SIZE * SOURCE_SIZE)
	lod := 0.5 * math.log2(max(cone / texel, 1))
	u, v := octahedral_uv(direction)
	c := sample((^Map)(data), f32(u), f32(v), f32(lod))
	return {f64(c.r), f64(c.g), f64(c.b)}
}

// The direction of the brightest 4x4 block of the source, when it stands out.
@(private = "file")
find_sun :: proc(source: Float_Image) -> (direction: vmath.Vec3, found: bool) {
	BLOCK :: 4
	size := source.width
	total, best: f32
	best_x, best_y: int
	for y := 0; y < size; y += BLOCK {
		for x := 0; x < size; x += BLOCK {
			sum: f32
			for dy in 0 ..< BLOCK {
				for dx in 0 ..< BLOCK {
					texel := source.texels[(y + dy) * size + x + dx]
					sum += luminance(texel.rgb)
				}
			}

			total += sum
			if sum > best {
				best, best_x, best_y = sum, x, y
			}
		}
	}

	blocks := f32(size / BLOCK * (size / BLOCK))
	if !(best * blocks > total * SUN_CONTRAST) {
		return {}, false
	}
	d := inverse_octahedral(
		(f64(best_x) + BLOCK / 2.0) / f64(size),
		(f64(best_y) + BLOCK / 2.0) / f64(size),
	)
	return {f32(d.x), f32(d.y), f32(d.z)}, true
}
