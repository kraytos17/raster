package atmosphere

// What a clear day looks like with the sun at some height. The model is Hillaire's
// (A Scalable and Production Ready Sky and Atmosphere Rendering Technique, 2020),
// seen from the ground.

import "core:math"
import "core:sync"
import "src:vmath"

// Distances in km, scattering and absorption per km.
@(private = "file")
GROUND_RADIUS :: 6360

@(private = "file")
AIR_TOP :: 100

@(private = "file")
EYE_HEIGHT :: 0.2

@(private = "file")
RAYLEIGH :: vmath.Vec3{5.802e-3, 13.558e-3, 33.1e-3}

@(private = "file")
OZONE :: vmath.Vec3{0.650e-3, 1.881e-3, 0.085e-3}

@(private = "file")
HAZE :: 3.996e-3

@(private = "file")
HAZE_ABSORBED :: 4.40e-3

// How far haze scatters forwards. Less than the 0.8 of real haze: the peak around
// the sun is in the panorama's glow, which moves on its own.
@(private = "file")
HAZE_FORWARD :: 0.5

@(private = "file")
GROUND_ALBEDO :: 0.2

// How much of the ground stands up to face a low sun: it is not all level.
@(private = "file")
GROUND_RELIEF :: 0.2

// Side of the octahedral map of a modelled sky. The change between two is smooth.
SKY_SIZE :: 32

SKY_LEVELS :: 6

IRRADIANCE_LEVEL :: 2 // 8 x 8

// A clear sky under a sun of strength 1.
Model :: struct {
	sun:        vmath.Vec3, // the sunlight that reaches the ground
	sky:        vmath.Vec3, // skylight on level ground
	ground:     vmath.Vec3, // both on the ground
	air:        f32, // that the sunlight crosses, times that from overhead
	// The light from each direction, ground included, with its mip chain.
	levels:     [SKY_SIZE * SKY_SIZE * 4 / 3 + 1][4]f32,
	irradiance: [SKY_SIZE * SKY_SIZE >> (2 * IRRADIANCE_LEVEL)][4]f32,
}

@(private = "file")
SHELLS :: 12

// The sky with the sun toward `sun`, a unit direction.
compute :: proc(sky: ^Model, sun: vmath.Vec3) {
	sync.once_do(&sunlight_once, sunlight_init)
	sky.sun = sunlight(EYE_HEIGHT, sun.y)
	// The air is a thin shell, which matters near the horizon.
	sky.air = 1 / (sun.y + 0.15 * math.pow(math.to_degrees(math.asin(sun.y)) + 3.885, -1.253))

	// Light scattered more than once comes evenly from everywhere, and depends on
	// the height alone.
	AROUND :: 8
	UP :: 8

	haze: [SHELLS]vmath.Vec3
	for &scattered, shell in haze {
		once, again: vmath.Vec3
		for i in 0 ..< UP {
			y := (f32(i) + 0.5) / UP * 2 - 1
			for k in 0 ..< AROUND {
				s, c := math.sincos((f32(k) + 0.5) / AROUND * math.TAU)
				across := math.sqrt(1 - y * y)
				light, share := march(shell_height(f32(shell)), {across * s, y, across * c}, sun)
				once += light / (UP * AROUND)
				again += share / (UP * AROUND)
			}
		}
		scattered = once / (1 - again)
	}

	above: vmath.Vec3
	texels := sky.levels[:SKY_SIZE * SKY_SIZE]
	directions: [SKY_SIZE * SKY_SIZE]vmath.Vec3
	whole: f32
	for &texel, i in texels {
		direction, area := texel_area(i, SKY_SIZE)
		directions[i] = direction
		whole += area
		if direction.y > 0 {
			light, _ := march(EYE_HEIGHT, direction, sun, &haze)
			texel.rgb = {light.x, light.y, light.z}
			above += light * (direction.y * area)
		}
	}

	sky.sky = above * (4 * math.PI / whole)
	sky.ground = sky.sun * math.lerp(sun.y, 1, f32(GROUND_RELIEF)) + sky.sky
	bounced := sky.ground * (GROUND_ALBEDO / math.PI)
	for &texel, i in texels {
		if directions[i].y <= 0 {
			texel.rgb = {bounced.x, bounced.y, bounced.z}
		}
	}

	at, size := 0, SKY_SIZE
	for size > 1 {
		half := size / 2
		finer, coarser := sky.levels[at:][:size * size], sky.levels[at + size * size:]
		for y in 0 ..< half {
			for x in 0 ..< half {
				row := 2 * y * size + 2 * x
				sum := finer[row] + finer[row + 1] + finer[row + size] + finer[row + size + 1]
				coarser[y * half + x] = sum * 0.25
			}
		}
		at, size = at + size * size, half
	}

	SIDE :: SKY_SIZE >> IRRADIANCE_LEVEL
	coarse := sky.levels[SKY_SIZE * SKY_SIZE * 5 / 4:][:SIDE * SIDE]
	for &texel, i in sky.irradiance {
		normal, _ := texel_area(i, SIDE)
		for light, k in coarse {
			direction, area := texel_area(k, SIDE)
			texel += light * (area * max(vmath.dot(normal, direction), 0))
		}
	}
}

// The middle of a texel of an octahedral map and, up to a common factor, the solid
// angle it covers.
@(private = "file")
texel_area :: proc(index, size: int) -> (direction: vmath.Vec3, area: f32) {
	u := (f64(index % size) + 0.5) / f64(size)
	v := (f64(index / size) + 0.5) / f64(size)
	d := vmath.octahedral_decode(u, v)
	direction = {f32(d.x), f32(d.y), f32(d.z)}
	across := abs(direction.x) + abs(direction.y) + abs(direction.z)
	return direction, across * across * across
}

@(private = "file")
shell_height :: proc(shell: f32) -> f32 {
	share := shell / (SHELLS - 1)
	return EYE_HEIGHT + (AIR_TOP * 0.6 - EYE_HEIGHT) * share * share
}

// The light that a ray from `height` gathers. With `haze`, for a viewer. Without,
// for haze itself: scattered evenly and off the ground too, and with the share of
// even light of strength 1 all around that would be scattered back in `again`.
@(private = "file")
march :: proc(
	height: f32,
	direction, sun: vmath.Vec3,
	haze: ^[SHELLS]vmath.Vec3 = nil,
) -> (
	light, again: vmath.Vec3,
) {
	STEPS :: 20
	start := GROUND_RADIUS + height
	reach := distance_to(start, direction.y, GROUND_RADIUS + AIR_TOP)
	down := distance_to(start, direction.y, GROUND_RADIUS)
	grounded := direction.y < 0 && down > 0
	if grounded {
		reach = down
	}

	cosine := vmath.dot(direction, sun)
	clean, hazy: f32 = 1 / (4 * math.PI), 1 / (4 * math.PI)
	if haze != nil {
		clean = 3 / (16 * math.PI) * (1 + cosine * cosine)
		spread: f32 = 1 + HAZE_FORWARD * HAZE_FORWARD - 2 * HAZE_FORWARD * cosine
		hazy *= (1 - HAZE_FORWARD * HAZE_FORWARD) / (spread * math.sqrt(spread))
	}

	left: vmath.Vec3 = 1
	from: f32
	for step in 1 ..= STEPS {
		// Short steps first, where the air is dense.
		share := f32(step) / STEPS
		to := reach * share * share
		middle, length := (from + to) * 0.5, to - from
		from = to
		up := start + direction.y * middle
		radius := math.sqrt(up * up + middle * middle * (1 - direction.y * direction.y))
		air := air_at(radius - GROUND_RADIUS)
		// How high the sun stands there.
		level := (sun.y * start + cosine * middle) / radius
		direct := sunlight(radius - GROUND_RADIUS, level)
		scattered := air.clean + air.hazy
		source := direct * (air.clean * clean + air.hazy * hazy)
		if haze != nil {
			at :=
				math.sqrt(
					clamp(
						(radius - GROUND_RADIUS - EYE_HEIGHT) / (AIR_TOP * 0.6 - EYE_HEIGHT),
						0,
						1,
					),
				) *
				(SHELLS - 1)

			shell := min(int(at), SHELLS - 2)
			source += scattered * math.lerp(haze[shell], haze[shell + 1], at - f32(shell))
		}

		passed := exp3(-air.extinct * length)
		taken := left * (1 - passed) / air.extinct
		light += source * taken
		again += scattered * taken
		left *= passed
	}
	if haze == nil && grounded {
		level := vmath.dot(vmath.normalize(vmath.Vec3{0, start, 0} + direction * reach), sun)
		if level > 0 {
			light += left * sunlight(0, level) * (level * GROUND_ALBEDO / math.PI)
		}
	}
	return light, again
}

// Along a ray that leaves the radius `start` with slope `y`, to the sphere of
// `radius`; negative if it misses.
@(private = "file")
distance_to :: proc(start, y, radius: f32) -> f32 {
	// In this form nothing large cancels for a start close to the sphere.
	beyond := (radius - start) * (radius + start)
	inside := start * start * y * y + beyond
	if inside < 0 {
		return -1
	}

	root := math.sqrt(inside)
	return -start * y + root if beyond >= 0 else -start * y - root
}

@(private = "file")
Air :: struct {
	clean, hazy, extinct: vmath.Vec3, // scattering by air and by haze, and all losses
}

@(private = "file")
air_at :: proc(height: f32) -> (air: Air) {
	air.clean = RAYLEIGH * math.exp(-height / 8)
	haze := math.exp(-height / 1.2)
	air.hazy = HAZE * haze
	ozone := OZONE * max(0, 1 - abs(height - 25) / 15)
	air.extinct = air.clean + air.hazy + HAZE_ABSORBED * haze + ozone
	return air
}

@(private = "file")
exp3 :: proc(v: vmath.Vec3) -> vmath.Vec3 {
	return {math.exp(v.x), math.exp(v.y), math.exp(v.z)}
}

// What is left of the sun's light at a height, with the sun so high over the
// horizon there. Both axes are denser where it changes fast.
@(private = "file")
SUNLIGHT_HEIGHTS :: 24

@(private = "file")
SUNLIGHT_SLOPES :: 64

@(private = "file")
SLOPE_LOWEST :: -0.15

@(private = "file")
sunlight_table: [SUNLIGHT_HEIGHTS][SUNLIGHT_SLOPES]vmath.Vec3

@(private = "file")
sunlight_once: sync.Once

@(private = "file")
sunlight_init :: proc() {
	STEPS :: 32
	for &row, i in sunlight_table {
		share := f32(i) / (SUNLIGHT_HEIGHTS - 1)
		start := GROUND_RADIUS + AIR_TOP * share * share
		for &light, k in row {
			slope := f32(k) / (SUNLIGHT_SLOPES - 1)
			y := SLOPE_LOWEST + (1 - SLOPE_LOWEST) * slope * slope
			if y < 0 && distance_to(start, y, GROUND_RADIUS) > 0 {
				continue
			}

			reach := distance_to(start, y, GROUND_RADIUS + AIR_TOP)
			depth: vmath.Vec3
			from: f32
			for step in 1 ..= STEPS {
				along := f32(step) / STEPS
				to := reach * along * along
				middle := (from + to) * 0.5
				up := start + y * middle
				radius := math.sqrt(up * up + middle * middle * (1 - y * y))
				depth += air_at(radius - GROUND_RADIUS).extinct * (to - from)
				from = to
			}
			light = exp3(-depth)
		}
	}
}

@(private = "file")
sunlight :: proc(height, y: f32) -> vmath.Vec3 {
	if y <= SLOPE_LOWEST {
		return 0
	}

	row := math.sqrt(clamp(height / AIR_TOP, 0, 1)) * (SUNLIGHT_HEIGHTS - 1)
	column := math.sqrt(min((y - SLOPE_LOWEST) / (1 - SLOPE_LOWEST), 1)) * (SUNLIGHT_SLOPES - 1)
	i, k := min(int(row), SUNLIGHT_HEIGHTS - 2), min(int(column), SUNLIGHT_SLOPES - 2)
	fraction := column - f32(k)
	low := math.lerp(sunlight_table[i][k], sunlight_table[i][k + 1], fraction)
	high := math.lerp(sunlight_table[i + 1][k], sunlight_table[i + 1][k + 1], fraction)
	return math.lerp(low, high, row - f32(i))
}
