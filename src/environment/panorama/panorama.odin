package panorama

// Lighting and backdrop maps made from an equirectangular 360 degree picture:
// its middle column looks along -Z, its right half turns toward +X and its top
// row is straight up.

import "core:math"
import "core:time"
import "src:asset"
import environments "src:environment"
import "src:logs"
import "src:vmath"

// Sides of the octahedral maps made from a panorama.
SOURCE_SIZE :: 256

@(private = "file")
IRRADIANCE_SIZE :: 16

@(private = "file")
SPECULAR_SIZE :: 128

// Brightest value that lights a surface: a sun's thousands would turn into
// sparkles.
@(private = "file")
LIGHT_MAX :: 16

// The mean brightness, in the geometric sense, that exposure 1 brings a
// panorama to.
@(private = "file")
EXPOSED_MEAN :: 0.35

// The brightest a white surface facing the sun may get, sky included. A sunny
// picture is exposed for what the sun lights, not for its sky.
@(private = "file")
WHITE_MAX :: 1.4

// How far above the mean the brightest spot has to be to count as a sun.
@(private = "file")
SUN_CONTRAST :: 10

// What is brighter than this at exposure 1, within SUN_REACH radians of the middle
// of the sun, is its light. The rest is sky.
@(private = "file")
SUN_FLOOR :: 4

@(private = "file")
SUN_REACH :: 0.45

// The largest a light may be, in radians from its middle to its edge, to be taken
// out of the reflections as well.
@(private = "file")
SUN_COMPACT :: 0.1

// A sun that gives less than this share of the sky's light is left in the sky.
@(private = "file")
SUN_SHARE :: 0.05

Panorama :: struct {
	pixels:        [][3]f32,
	width, height: int,
	scale:         f32, // exposure
}

// Builds the maps for `pixels`, linear R,G,B of a `width` x `height` panorama.
// Its brightest spot, if that stands out, becomes `sun`.
build :: proc(
	pixels: [][3]f32,
	width, height: int,
	exposure: f32,
	allocator := context.allocator,
) -> (
	env: environments.Ibl,
	sun: environments.Sun,
	has_sun: bool,
	err: asset.Error,
) {
	assert(len(pixels) == width * height && width > 0 && height > 0)
	start := time.tick_now()
	panorama := Panorama{pixels, width, height, EXPOSED_MEAN / log_average(pixels, width)}

	// The source the convolutions read: whole first, to find the sun.
	source := octahedral_image(&panorama, SOURCE_SIZE, 4) or_return
	defer delete(source.texels)
	if brightest, stands_out := find_sun(source); stands_out {
		sun = measure_sun(&panorama, brightest)
	}

	sky: f32
	without := alloc_image(SOURCE_SIZE) or_return
	defer delete(without.texels)
	for &texel, i in without.texels {
		texel.rgb = without_sun(source.texels[i].rgb, i, &sun)
		sky += min(environments.luminance(texel.rgb), LIGHT_MAX)
	}

	sky /= f32(len(without.texels))
	direct := environments.luminance({sun.radiance.r, sun.radiance.g, sun.radiance.b}) / math.PI
	has_sun = direct > SUN_SHARE * sky
	if !has_sun {
		sun = {}
		copy(without.texels, source.texels)
	}

	scale := exposure * min(1, WHITE_MAX / (direct + sky))
	panorama.scale *= scale
	sun.radiance *= scale
	for image in ([]environments.Float_Image{source, without}) {
		for &texel in image.texels {
			for c in 0 ..< 3 {
				texel[c] = min(texel[c] * scale, LIGHT_MAX)
			}
		}
	}
	defer if err != .None {
		environments.destroy_ibl(&env)
	}

	env.backdrop = picture_init(&panorama, allocator) or_return
	reflections := source if sun.reflected else without
	env.irradiance, env.specular = light_maps(without, reflections, allocator) or_return
	logs.debug(
		.Environment,
		"panorama %dx%d: exposure %.3f, sun %v, %.1f degrees wide, maps in %.1f ms",
		width,
		height,
		panorama.scale,
		has_sun,
		math.to_degrees(2 * sun.size),
		time.duration_milliseconds(time.tick_since(start)),
	)
	if !has_sun || sun.reflected {
		logs.info(
			.Environment,
			"the light of this panorama cannot be moved, it has a sun: %v, too large for one: %v",
			has_sun,
			sun.reflected,
		)
		return env, sun, has_sun, .None
	}

	env.glow = environments.measure_glow(&env.backdrop, &sun)
	env.glow.open_sky = environments.is_open_sky(&env)
	if !env.glow.open_sky {
		logs.debug(.Environment, "no open sky around the sun, its colors stay when the sun moves")
	}
	// Again without what the sun lights up around itself, for when it moves.
	for &texel, i in without.texels {
		d := texel_direction(i, SOURCE_SIZE)
		direction := vmath.Vec3{f32(d.x), f32(d.y), f32(d.z)}
		if environments.in_glow(&env.glow, direction) {
			sky := environments.without_glow(&env, direction)
			for c in 0 ..< 3 {
				texel[c] = min(texel[c], sky[c])
			}
		}
	}

	day := &env.daylight
	day.plain_irradiance, day.plain_specular = light_maps(without, without, allocator) or_return
	environments.measure_halo(&env)
	return env, sun, has_sun, .None
}

// What lights a surface from all around: `diffuse` spread over a hemisphere, and
// `reflected` over the lobes of rising roughness. Both are octahedral, SOURCE_SIZE
// texels a side.
light_maps :: proc(
	diffuse, reflected: environments.Float_Image,
	allocator := context.allocator,
) -> (
	irradiance_map, specular_map: environments.Map,
	err: asset.Error,
) {
	filtered := source_map(diffuse) or_return
	irradiance := alloc_image(IRRADIANCE_SIZE) or_return
	defer delete(irradiance.texels)
	for &texel, i in irradiance.texels {
		direction := texel_direction(i, IRRADIANCE_SIZE)
		texel = texel_from(diffuse_irradiance(direction, filtered_radiance, &filtered))
	}
	if raw_data(reflected.texels) != raw_data(diffuse.texels) {
		filtered = source_map(reflected) or_return
	}

	specular: [8]environments.Float_Image // 128 down to 1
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

	irradiance_map = environments.init_floats({irradiance}, allocator) or_return
	specular_map, err = environments.init_floats(specular[:], allocator)
	if err != .None {
		environments.destroy(&irradiance_map)
	}
	return irradiance_map, specular_map, err
}

// The mip chain of a source image, in the temporary allocator.
@(private = "file")
source_map :: proc(
	source: environments.Float_Image,
) -> (
	result: environments.Map,
	err: asset.Error,
) {
	mips: [9]environments.Float_Image // 256 down to 1
	mips[0] = source
	defer for mip in mips[1:] {
		delete(mip.texels)
	}
	for i in 1 ..< len(mips) {
		mips[i] = halve_image(mips[i - 1]) or_return
	}
	return environments.init_floats(mips[:], context.temp_allocator)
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
			row += math.ln(f64(max(environments.luminance(pixels[y * width + x]), 1e-4)))
		}

		sum += row * area
		weight += area * f64(width)
	}
	return f32(math.exp(sum / weight))
}

// The exposed panorama along `direction`, bilinear.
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
alloc_image :: proc(size: int) -> (image: environments.Float_Image, err: asset.Error) {
	texels, alloc_err := make([][4]f32, size * size)
	if alloc_err != nil {
		return {}, asset.fail(.Environment, .AllocationFailed, "no memory for a %dx%d light image, %d KB: %v", size, size, size * size * size_of([4]f32) / 1024, alloc_err)
	}
	return {size, size, texels}, .None
}

@(private = "file")
texel_direction :: proc(index, size: int) -> [3]f64 {
	u := (f64(index % size) + 0.5) / f64(size)
	v := (f64(index / size) + 0.5) / f64(size)
	return vmath.octahedral_decode(u, v)
}

@(private = "file")
texel_from :: proc(c: [3]f64) -> [4]f32 {
	return {f32(c.r), f32(c.g), f32(c.b), 0}
}

// The panorama as an octahedral map, each texel the mean of `taps` x `taps`
// samples, so that a small sun is not missed.
@(private = "file")
octahedral_image :: proc(
	p: ^Panorama,
	size, taps: int,
) -> (
	image: environments.Float_Image,
	err: asset.Error,
) {
	image = alloc_image(size) or_return
	for &texel, i in image.texels {
		sum: [3]f32
		for ty in 0 ..< taps {
			for tx in 0 ..< taps {
				u := (f64(i % size) + (f64(tx) + 0.5) / f64(taps)) / f64(size)
				v := (f64(i / size) + (f64(ty) + 0.5) / f64(taps)) / f64(size)
				sum += sample_panorama(p, vmath.octahedral_decode(u, v))
			}
		}

		sum /= f32(taps * taps)
		texel = {sum.r, sum.g, sum.b, 0}
	}
	return image, .None
}

@(private = "file")
halve_image :: proc(
	image: environments.Float_Image,
) -> (
	half: environments.Float_Image,
	err: asset.Error,
) {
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
	u, v := vmath.octahedral_uv(direction)
	c := environments.sample((^environments.Map)(data), f32(u), f32(v), f32(lod))
	return {f64(c.r), f64(c.g), f64(c.b)}
}

// The direction of the brightest 4x4 block of the source, when it stands out.
@(private = "file")
find_sun :: proc(source: environments.Float_Image) -> (direction: vmath.Vec3, found: bool) {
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
					sum += environments.luminance(texel.rgb)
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
	d := vmath.octahedral_decode(
		(f64(best_x) + BLOCK / 2.0) / f64(size),
		(f64(best_y) + BLOCK / 2.0) / f64(size),
	)
	return {f32(d.x), f32(d.y), f32(d.z)}, true
}

// The light around the brightest spot of a panorama that has no exposure yet.
@(private = "file")
measure_sun :: proc(p: ^Panorama, brightest: vmath.Vec3) -> (sun: environments.Sun) {
	sun.toward = brightest
	// Again around the middle found first: the brightest spot may be off it.
	for _ in 0 ..< 2 {
		axis := [3]f64{f64(sun.toward.x), f64(sun.toward.y), f64(sun.toward.z)}
		middle, energy: [3]f64
		spread, weight: f64
		for y in 0 ..< p.height {
			polar := (f64(y) + 0.5) / f64(p.height) * math.PI
			if abs(polar - math.acos(clamp(axis.y, -1, 1))) > SUN_REACH {
				continue
			}

			sine, cosine := math.sincos(polar)
			area := sine * (math.PI / f64(p.height)) * (math.TAU / f64(p.width))
			for x in 0 ..< p.width {
				light := p.pixels[y * p.width + x] * p.scale
				bright := environments.luminance(light)
				if bright <= SUN_FLOOR {
					continue
				}

				around := ((f64(x) + 0.5) / f64(p.width) - 0.5) * math.TAU
				s, c := math.sincos(around)
				direction := [3]f64{sine * s, cosine, -sine * c}
				facing := direction.x * axis.x + direction.y * axis.y + direction.z * axis.z
				if facing < math.cos(f64(SUN_REACH)) {
					continue
				}

				kept := f64(1 - SUN_FLOOR / bright) * area
				for channel in 0 ..< 3 {
					energy[channel] += f64(light[channel]) * kept * facing
				}

				share := f64(bright) * kept
				middle += direction * share
				spread += 2 * (1 - facing) * share // the square of a small angle
				weight += share
			}
		}
		if weight == 0 {
			return {}
		}

		sun.toward = vmath.normalize({f32(middle.x), f32(middle.y), f32(middle.z)})
		sun.radiance = {f32(energy.r), f32(energy.g), f32(energy.b)}
		// An even disc has a mean square of half its radius squared.
		sun.size = f32(math.sqrt(2 * spread / weight))
	}

	sun.reflected = sun.size > SUN_COMPACT
	return sun
}

// The light of texel `index` of a source image that is not the sun's.
@(private = "file")
without_sun :: proc(light: [3]f32, index: int, sun: ^environments.Sun) -> [3]f32 {
	bright := environments.luminance(light)
	if bright <= SUN_FLOOR || sun.radiance == {} {
		return light
	}

	d := texel_direction(index, SOURCE_SIZE)
	facing := vmath.dot(sun.toward, {f32(d.x), f32(d.y), f32(d.z)})
	return light * (SUN_FLOOR / bright) if facing > math.cos(f32(SUN_REACH)) else light
}
