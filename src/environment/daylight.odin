package environment

// What a clear day looks like with the sun at some height, to carry a photographed
// sky over to another: each of its colours is scaled by how much the modelled sky
// changes there. The model is Hillaire's (A Scalable and Production Ready Sky and
// Atmosphere Rendering Technique, 2020), seen from the ground.

import "core:math"
import "core:sync"
import "src:asset"
import "src:logs"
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
@(private = "file")
SKY_SIZE :: 32

@(private = "file")
SKY_LEVELS :: 6

@(private = "file")
IRRADIANCE_LEVEL :: 2 // 8 x 8

// The share of a loss of light that the exposure makes up for, as eyes do. The
// rest shows: evening is darker than noon. A gain is made up for entirely.
@(private = "file")
ADAPTED :: 0.6

// The glow around the sun in a lighting map: how bright it is at distances from the
// sun, as in Glow but up to its opposite.
@(private = "file")
HALO_RINGS :: 32

@(private = "file")
HALO_REACH :: 2

@(private = "file")
Halo :: [HALO_RINGS + 1]f32

// How the light of a panorama differs from what was photographed.
Daylight :: struct {
	height:           f32, // sine of the sun's height; 0 for as photographed
	sun:              vmath.Vec3, // times the sun's own radiance
	tint:             Map, // times the light from each direction, in mips; if open_sky
	// The lighting maps as photographed, kept once they are changed.
	irradiance:       [][4]f32,
	specular:         [][4]f32,
	// The same without the glow of the sun, and that glow. Only if it can be moved.
	plain_irradiance: Map,
	plain_specular:   Map,
	halo_irradiance:  Halo,
	halo_specular:    [8]Halo, // by level
}

@(private)
daylight_destroy :: proc(env: ^Ibl) {
	destroy(&env.daylight.tint)
	destroy(&env.daylight.plain_irradiance)
	destroy(&env.daylight.plain_specular)
	delete(env.daylight.irradiance, env.irradiance.allocator)
	delete(env.daylight.specular, env.specular.allocator)
	env.daylight = {}
}

// How much bluer than red the light from overhead has to be for a sky.
@(private = "file")
SKY_BLUE :: 1.2

// Whether a panorama as photographed shows a sun in an open sky, not a lamp.
@(private)
is_open_sky :: proc(env: ^Ibl) -> bool {
	uv := vmath.octahedral_encode({0, 1, 0})
	overhead := sample(&env.specular, uv.x, uv.y, 4)
	return env.glow.home.y > 0 && overhead.b > SKY_BLUE * overhead.r
}

// Finds the glow that the lighting maps have and the plain ones do not.
@(private)
measure_halo :: proc(env: ^Ibl) {
	AROUND :: 32
	day := &env.daylight
	home := env.glow.home
	up: vmath.Vec3 = {1, 0, 0} if abs(home.y) > 0.9 else {0, 1, 0}
	right := vmath.normalize(vmath.cross(up, home))
	top := vmath.cross(home, right)
	for ring in 0 ..= HALO_RINGS {
		share := f32(ring) / HALO_RINGS
		sine, cosine := math.sincos(2 * math.asin(share * share * HALO_REACH / 2))
		for step in 0 ..< AROUND {
			s, c := math.sincos(f32(step) * math.TAU / AROUND)
			uv := vmath.octahedral_encode(home * cosine + (right * c + top * s) * sine)
			glow :: proc(whole, plain: ^Map, uv: vmath.Vec2, level: int) -> f32 {
				lit := sample(whole, uv.x, uv.y, f32(level))
				return brightness(lit - sample(plain, uv.x, uv.y, f32(level))) / AROUND
			}

			day.halo_irradiance[ring] += glow(&env.irradiance, &day.plain_irradiance, uv, 0)
			for &halo, level in day.halo_specular {
				halo[ring] += glow(&env.specular, &day.plain_specular, uv, level)
			}
		}
	}
}

// Shows the sun or lamp of a panorama toward `shown`, a unit direction in the maps
// above the horizon, or zero for as photographed. An open sky and its light change
// colour with it. Nothing changes if the panorama has none that can be moved.
set_daylight :: proc(env: ^Ibl, shown: vmath.Vec3) -> asset.Error {
	day := &env.daylight
	if env.glow.home == {} || shown.y == day.height {
		env.glow.shown = shown
		return .None
	}
	if len(day.irradiance) == 0 {
		// Both or neither: one alone would count as kept.
		irradiance_kept := clone_texels(&env.irradiance) or_return
		specular_kept, err := clone_texels(&env.specular)
		if err != .None {
			delete(irradiance_kept, env.irradiance.allocator)
			return err
		}
		day.irradiance, day.specular = irradiance_kept, specular_kept
	}
	if shown == {} {
		day.height = 0
		copy(env.irradiance.texels, day.irradiance)
		copy(env.specular.texels, day.specular)
		env.glow.shown = shown
		return .None
	}

	tints: [2]^Map // of the irradiance and of the specular map
	irradiance: Map
	sun: vmath.Vec3 = 1
	around: vmath.Vec3 = 1
	if env.glow.open_sky {
		irradiance, sun = change_sky(env, shown) or_return
		tints = {&irradiance, &day.tint}
		around = tint_at(day, shown)
	}

	color := env.glow.color * sun
	env.glow.strength = glow_strength(&env.glow, color, around)
	color /= brightness(env.glow.color)
	halos := day.halo_specular[:]
	relight(&env.irradiance, &day.plain_irradiance, tints[0], {day.halo_irradiance}, shown, color)
	relight(&env.specular, &day.plain_specular, tints[1], halos, shown, color)
	day.sun = sun
	env.glow.shown = shown
	day.height = shown.y
	logs.trace(
		.Environment,
		"sun shown %.1f degrees high, open sky %v",
		math.to_degrees(math.asin(clamp(shown.y, -1, 1))),
		env.glow.open_sky,
	)
	return .None
}

// Works out how the light changes from an open sky as photographed to one with the
// sun toward `shown`. Also returns the change of the irradiance, in the temporary
// allocator.
@(private = "file")
change_sky :: proc(
	env: ^Ibl,
	shown: vmath.Vec3,
) -> (
	irradiance: Map,
	sun: vmath.Vec3,
	err: asset.Error,
) {
	day := &env.daylight
	old, new: Modelled_Sky
	model_sky(&old, env.glow.home)
	model_sky(&new, shown)
	// What faces the sun and the ground gain differently: between the two.
	change := math.sqrt(
		brightness(new.sun + new.sky) /
		brightness(old.sun + old.sky) *
		brightness(new.ground) /
		brightness(old.ground),
	)

	exposure := math.pow(change, -ADAPTED if change < 1 else -1)
	sun = new.sun / old.sun * clearing(env.glow.color / old.sun, old.air, new.air) * exposure
	images: [SKY_LEVELS]Float_Image
	first := 0
	for &image, i in images {
		size := SKY_SIZE >> uint(i)
		image = {size, size, new.levels[first:][:size * size]}
		for &texel, k in image.texels {
			texel.rgb = texel.rgb / old.levels[first + k].rgb * exposure
		}
		first += size * size
	}
	for &texel, i in new.irradiance {
		texel.rgb = texel.rgb / old.irradiance[i].rgb * exposure
	}

	tint := init_floats(images[:], env.irradiance.allocator) or_return
	defer destroy(&tint)
	side := SKY_SIZE >> IRRADIANCE_LEVEL
	irradiance = init_floats({{side, side, new.irradiance[:]}}, context.temp_allocator) or_return
	destroy(&day.tint)
	day.tint = tint
	tint = {}
	return
}

// How much less a sun is coloured by haze that the modelled air lacks once its light
// takes a shorter way through it. `excess` is that colour, at any strength.
@(private = "file")
clearing :: proc(excess: vmath.Vec3, old_air, new_air: f32) -> (times: vmath.Vec3) {
	less := min(new_air / old_air, 1) - 1
	most := max(excess.x, excess.y, excess.z)
	for c in 0 ..< 3 {
		times[c] = math.pow(max(excess[c] / most, 0.01), less)
	}
	return times
}

@(private)
tint_at :: proc(day: ^Daylight, direction: vmath.Vec3) -> vmath.Vec3 {
	uv := vmath.octahedral_encode(direction)
	return sample(&day.tint, uv.x, uv.y, 0)
}

@(private = "file")
clone_texels :: proc(environment: ^Map) -> (texels: [][4]f32, err: asset.Error) {
	copied, alloc_err := make([][4]f32, len(environment.texels), environment.allocator)
	if alloc_err != nil {
		return nil, asset.fail(
			.Environment,
			.AllocationFailed,
			"no memory to keep %d texels of the photographed light, %d KB: %v",
			len(environment.texels),
			len(environment.texels) * size_of([4]f32) / 1024,
			alloc_err,
		)
	}

	copy(copied, environment.texels)
	return copied, .None
}

// `target` from the map without the glow, each texel times the tint of its
// direction, averaged over about as much of the sky as the texel stands for. The
// glow goes on top, around `shown`, in the colour of the sun. No tint for as it is.
@(private = "file")
relight :: proc(target, plain, tint: ^Map, halos: []Halo, shown, color: vmath.Vec3) {
	for level, i in target.levels {
		halo := &halos[i]
		lod := math.log2(tint.levels[0].width / level.width) if tint != nil else 0
		first := int(level.first)
		stride := int(level.stride)
		for row in 0 ..< int(level.height) + 2 {
			for column in 0 ..< stride {
				x, y := vmath.octahedral_fold(
					column - 1,
					row - 1,
					int(level.width),
					int(level.height),
				)

				u, v := (f32(x) + 0.5) / level.width, (f32(y) + 0.5) / level.height
				at := first + row * stride + column
				texel := plain.texels[at]
				if tint != nil {
					times := sample(tint, u, v, max(lod, 0))
					texel.rgb *= {times.x, times.y, times.z}
				}

				d := vmath.octahedral_decode(f64(u), f64(v))
				distance := vmath.length(vmath.Vec3{f32(d.x), f32(d.y), f32(d.z)} - shown)
				along := math.sqrt(min(distance / HALO_REACH, 1)) * HALO_RINGS
				ring := min(int(along), HALO_RINGS - 1)
				glow := max(math.lerp(halo[ring], halo[ring + 1], along - f32(ring)), 0)
				texel.rgb += {color.x, color.y, color.z} * glow
				target.texels[at] = texel
			}
		}
	}
}

// A clear sky under a sun of strength 1.
@(private = "file")
Modelled_Sky :: struct {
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

@(private = "file")
model_sky :: proc(sky: ^Modelled_Sky, sun: vmath.Vec3) {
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
	image := Float_Image{SKY_SIZE, SKY_SIZE, sky.levels[:SKY_SIZE * SKY_SIZE]}
	directions: [SKY_SIZE * SKY_SIZE]vmath.Vec3
	whole: f32
	for &texel, i in image.texels {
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
	for &texel, i in image.texels {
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
