package environment

import "core:math"
import "core:simd"
import "core:slice"
import "src:pbr"
import "src:vmath"
import "src:wide"

// A turn about the vertical, as the sine of the angle and its cosine less one, so
// that the zero value leaves a direction exactly as it is.
Turn :: struct {
	sine, cosine_less_one: f32,
}

turn_by :: proc(radians: f32) -> Turn {
	sine, cosine := math.sincos(radians)
	return {sine, cosine - 1}
}

// The x and z, in the maps, of a direction in the scene.
into_map :: #force_inline proc(turn: Turn, x, z: $T) -> (T, T) {
	sine, less := T(turn.sine), T(turn.cosine_less_one)
	return x + (x * less - z * sine), z + (z * less + x * sine)
}

@(private = "file")
GLOW_RINGS :: 48

// How far the glow reaches, as the distance of points on the unit sphere.
@(private = "file")
GLOW_REACH :: 0.5

// Where the sun is this much brighter than the sky, too little of the sky is left in
// the picture to bring back.
@(private = "file")
GLOW_BURNT_OUT :: 5

// How much brighter the sun makes a panorama around itself. Dividing by it takes
// the sun out of the picture, and multiplying puts it elsewhere, behind the clouds
// that are there.
Glow :: struct {
	home:     vmath.Vec3, // where the sun is in the map; zero if it cannot be moved
	shown:    vmath.Vec3, // where to show it instead, in the map; zero for at home
	color:    vmath.Vec3, // of the sun as photographed, at any strength
	strength: vmath.Vec3, // times `excess`: over the light around `shown`
	open_sky: bool, // it is the sun, not a lamp
	sky:      vmath.Vec3, // the light at the edge of the glow
	burnt:    f32, // the distance within which the picture shows only the sun
	gain:     [GLOW_RINGS + 1]vmath.Vec3, // over `sky`, from the middle out
	excess:   [GLOW_RINGS + 1]f32, // by brightness, 0 at the edge
}

// Rings are packed towards the middle, where a sun is much smaller than its glow.
@(private = "file")
ring_distance :: proc(ring: int) -> f32 {
	share := f32(ring) / GLOW_RINGS
	return share * share * GLOW_REACH
}

@(private)
measure_glow :: proc(backdrop: ^Picture, sun: ^Sun) -> (glow: Glow) {
	home := sun.toward
	AROUND :: 64

	around: [3][AROUND]f32
	up: vmath.Vec3 = {1, 0, 0} if abs(home.y) > 0.9 else {0, 1, 0}
	right := vmath.normalize(vmath.cross(up, home))
	top := vmath.cross(home, right)
	glow.home, glow.color = home, sun.radiance
	outer: vmath.Vec3 = 1
	#reverse for &gain, ring in glow.gain {
		// The angle whose chord is the ring's distance.
		sine, cosine := math.sincos(2 * math.asin(ring_distance(ring) / 2))
		for step in 0 ..< AROUND {
			s, c := math.sincos(f32(step) * math.TAU / AROUND)
			direction := home * cosine + (right * c + top * s) * sine
			direction.y = same_side(direction.y, home.y)
			uv := pbr.octahedral_encode(direction)
			light := look(backdrop, uv)
			for c in 0 ..< 3 {
				around[c][step] = light[c]
			}
		}
		// The lower quartile, so that a bright cloud on one side does not count as glow.
		for c in 0 ..< 3 {
			slice.sort(around[c][:])
			gain[c] = around[c][AROUND / 4]
		}
		if ring == GLOW_RINGS {
			for c in 0 ..< 3 {
				glow.sky[c] = max(gain[c], 1e-4)
			}
		}
		// The sky varies too, but a glow only grows towards the sun.
		for c in 0 ..< 3 {
			gain[c] = max(gain[c] / glow.sky[c], outer[c])
		}

		outer = gain
		glow.excess[ring] = brightness(gain * glow.sky) / brightness(glow.sky) - 1
		if glow.burnt == 0 && max(gain.x, gain.y, gain.z) > GLOW_BURNT_OUT {
			glow.burnt = ring_distance(min(ring + 1, GLOW_RINGS))
		}
	}

	// Behind haze the disc itself may be no brighter than that.
	glow.burnt = max(glow.burnt, 1.5 * sun.size)
	return glow
}

// How strong the glow is to be shown around `shown`: `light` is the sun's own
// colour there, on the scale of `color`, and `tint` what the sky became.
@(private)
glow_strength :: proc(glow: ^Glow, light, tint: vmath.Vec3) -> vmath.Vec3 {
	return light / brightness(glow.color) * brightness(glow.sky) / (glow.sky * tint)
}

@(private)
brightness :: proc(light: vmath.Vec3) -> f32 {
	return luminance({light.x, light.y, light.z})
}

// `y` mirrored in the horizon if need be, to look at the sky and not at the ground
// for what surrounds a direction in the sky, and the other way round.
@(private = "file")
same_side :: proc(y, of: f32) -> f32 {
	return math.copy_sign(y, of)
}

// Where between the rings a distance from the sun is; the edge if beyond them.
@(private = "file")
ring_at :: proc(distance: f32) -> (ring: int, fraction: f32) {
	at := math.sqrt(min(distance, GLOW_REACH) / GLOW_REACH) * GLOW_RINGS
	ring = min(int(at), GLOW_RINGS - 1)
	return ring, at - f32(ring)
}

// Whether the sun as photographed lights up what is seen in a direction.
@(private)
in_glow :: proc(glow: ^Glow, direction: vmath.Vec3) -> bool {
	return vmath.length(direction - glow.home) < GLOW_REACH
}

// The picture at a direction in the map with its own sun taken out. What the sun hid
// is filled in with a mirror image of the sky around it, which has no edge, going
// over to plain sky in the middle, where the mirror image would swirl.
@(private)
without_glow :: proc(env: ^Ibl, direction: vmath.Vec3) -> vmath.Vec3 {
	glow := &env.glow
	direction := direction
	plain: f32
	if distance := vmath.length(direction - glow.home); distance < glow.burnt {
		aside := direction - glow.home * vmath.dot(direction, glow.home)
		width := vmath.length(aside)
		plain = math.smoothstep(f32(0.2), 0.7, 1 - distance / glow.burnt)
		if width == 0 {
			return glow.sky
		}

		sine, cosine := math.sincos(2 * math.asin((2 * glow.burnt - distance) / 2))
		side := direction.y
		direction = glow.home * cosine + aside * (sine / width)
		direction.y = same_side(direction.y, side)
	}

	uv := pbr.octahedral_encode(direction)
	ring, fraction := ring_at(vmath.length(direction - glow.home))
	gain := math.lerp(glow.gain[ring], glow.gain[ring + 1], fraction)
	light := look(&env.backdrop, uv) / gain
	return light + (glow.sky - light) * plain
}

// The surroundings as seen in directions of the scene, of any length. Only with a
// backdrop.
seen8 :: proc(env: ^Ibl, dx, dy, dz: #simd[8]f32) -> (light: Rgb8) {
	distances :: #force_inline proc(x, y, z: #simd[8]f32, from: vmath.Vec3) -> #simd[8]f32 {
		dx, dy, dz := x - from.x, y - from.y, z - from.z
		return simd.sqrt(dx * dx + dy * dy + dz * dz)
	}

	x, z := into_map(env.turn, dx, dz)
	y := dy
	u, v := wide.octahedral_encode(x, y, z)
	light = look8(&env.backdrop, u, v)
	glow := &env.glow
	if glow.shown == {} || glow.home == {} {
		return light
	}
	if glow.open_sky {
		light *= sample_base8(&env.daylight.tint, u, v)
	}

	x, y, z = wide.normalize(x, y, z)
	old, new := distances(x, y, z, glow.home), distances(x, y, z, glow.shown)
	if simd.reduce_min(simd.min(old, new)) >= GLOW_REACH {
		return light
	}

	// Close to either sun: one direction at a time.
	from, to := simd.to_array(old), simd.to_array(new)
	xs, ys, zs := simd.to_array(x), simd.to_array(y), simd.to_array(z)
	colors := [3][8]f32{simd.to_array(light.r), simd.to_array(light.g), simd.to_array(light.b)}
	for lane in 0 ..< 8 {
		color := vmath.Vec3{colors.r[lane], colors.g[lane], colors.b[lane]}
		if from[lane] < GLOW_REACH {
			direction := vmath.Vec3{xs[lane], ys[lane], zs[lane]}
			color = without_glow(env, direction)
			if glow.open_sky {
				color *= tint_at(&env.daylight, direction)
			}
		}
		if to[lane] < GLOW_REACH {
			ring, fraction := ring_at(to[lane])
			excess := math.lerp(glow.excess[ring], glow.excess[ring + 1], fraction)
			color *= 1 + glow.strength * excess
		}
		colors.r[lane], colors.g[lane], colors.b[lane] = color.r, color.g, color.b
	}
	return {simd.from_array(colors.r), simd.from_array(colors.g), simd.from_array(colors.b)}
}

// One direction of seen8.
seen :: proc(env: ^Ibl, direction: vmath.Vec3) -> vmath.Vec3 {
	light := seen8(env, direction.x, direction.y, direction.z)
	return {simd.extract(light.r, 0), simd.extract(light.g, 0), simd.extract(light.b, 0)}
}
