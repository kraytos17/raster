package environment

import "core:math"
import "core:slice"
import "src:pbr"
import "src:vmath"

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
	home:  vmath.Vec3, // where the sun is in the map; zero if it cannot be moved
	shown: vmath.Vec3, // where to show it instead, in the map; zero for at home
	sky:   vmath.Vec3, // the light at the edge of the glow
	burnt: f32, // the distance within which the picture shows only the sun
	gain:  [GLOW_RINGS + 1]vmath.Vec3, // over `sky`, from the middle out
}

// Rings are packed towards the middle, where a sun is much smaller than its glow.
@(private = "file")
ring_distance :: proc(ring: int) -> f32 {
	share := f32(ring) / GLOW_RINGS
	return share * share * GLOW_REACH
}

@(private)
measure_glow :: proc(backdrop: ^Map, home: vmath.Vec3) -> (glow: Glow) {
	AROUND :: 64
	around: [3][AROUND]f32
	up: vmath.Vec3 = {1, 0, 0} if abs(home.y) > 0.9 else {0, 1, 0}
	right := vmath.normalize(vmath.cross(up, home))
	top := vmath.cross(home, right)
	glow.home = home
	#reverse for &gain, ring in glow.gain {
		// The angle whose chord is the ring's distance.
		sine, cosine := math.sincos(2 * math.asin(ring_distance(ring) / 2))
		for step in 0 ..< AROUND {
			s, c := math.sincos(f32(step) * math.TAU / AROUND)
			uv := pbr.octahedral_encode(home * cosine + (right * c + top * s) * sine)
			light := sample(backdrop, uv.x, uv.y, 0)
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
		// The sky is not everywhere darker than at the edge, but a glow only adds.
		for c in 0 ..< 3 {
			gain[c] = max(gain[c] / glow.sky[c], 1)
		}
		if glow.burnt == 0 && max(gain.x, gain.y, gain.z) > GLOW_BURNT_OUT {
			glow.burnt = ring_distance(min(ring + 1, GLOW_RINGS))
		}
	}
	return glow
}

@(private = "file")
gain_at :: proc(glow: ^Glow, direction, sun: vmath.Vec3) -> vmath.Vec3 {
	distance := vmath.length(direction - sun)
	if distance >= GLOW_REACH {
		return 1
	}

	at := math.sqrt(distance / GLOW_REACH) * GLOW_RINGS
	ring := min(int(at), GLOW_RINGS - 1)
	return math.lerp(glow.gain[ring], glow.gain[ring + 1], at - f32(ring))
}

// The picture at a direction in the map with its own sun taken out. What the sun hid
// is filled in with a mirror image of the sky around it, which has no edge, going
// over to plain sky in the middle, where the mirror image would swirl.
@(private = "file")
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
		direction = glow.home * cosine + aside * (sine / width)
	}

	uv := pbr.octahedral_encode(direction)
	light := sample(&env.backdrop, uv.x, uv.y, 0) / gain_at(glow, direction, glow.home)
	return light + (glow.sky - light) * plain
}

// The surroundings as seen along a unit direction of the scene. Only with a
// backdrop map.
seen :: proc(env: ^Ibl, direction: vmath.Vec3) -> vmath.Vec3 {
	direction := direction
	direction.x, direction.z = into_map(env.turn, direction.x, direction.z)
	glow := &env.glow
	if glow.shown == {} || glow.home == {} {
		uv := pbr.octahedral_encode(direction)
		return sample(&env.backdrop, uv.x, uv.y, 0)
	}
	return without_glow(env, direction) * gain_at(glow, direction, glow.shown)
}
