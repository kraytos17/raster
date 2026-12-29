package environment

// Carries a photographed sky over to another height of its sun: each of its colours
// is scaled by how much a modelled clear sky changes there.

import "core:math"
import "src:asset"
import "src:environment/atmosphere"
import "src:logs"
import "src:vmath"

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
is_open_sky :: proc(env: ^Ibl) -> bool {
	uv := vmath.octahedral_encode({0, 1, 0})
	overhead := sample(&env.specular, uv.x, uv.y, 4)
	return env.glow.home.y > 0 && overhead.b > SKY_BLUE * overhead.r
}

// Finds the glow that the lighting maps have and the plain ones do not.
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
	old, new: atmosphere.Model
	atmosphere.compute(&old, env.glow.home)
	atmosphere.compute(&new, shown)
	// What faces the sun and the ground gain differently: between the two.
	change := math.sqrt(
		brightness(new.sun + new.sky) /
		brightness(old.sun + old.sky) *
		brightness(new.ground) /
		brightness(old.ground),
	)

	exposure := math.pow(change, -ADAPTED if change < 1 else -1)
	sun = new.sun / old.sun * clearing(env.glow.color / old.sun, old.air, new.air) * exposure
	images: [atmosphere.SKY_LEVELS]Float_Image
	first := 0
	for &image, i in images {
		size := atmosphere.SKY_SIZE >> uint(i)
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
	side := atmosphere.SKY_SIZE >> atmosphere.IRRADIANCE_LEVEL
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
