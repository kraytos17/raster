package backdrop

// The floor drawn over the backdrop, and the ground of a panorama.

import "core:math"
import "core:simd"
import environments "src:environment"
import shadows "src:shadow"
import "src:vmath"
import "src:wide"

// How much of the floor a view shows. It fades out, with its shadow, as the eye
// sinks to floor level, and once the view tips far enough over the top that the
// floor would hang like a ceiling. `up` is the view's up vector.
@(private)
floor_strength :: proc(eye, up: vmath.Vec3, ground: ^Ground) -> f32 {
	// Height of the eye over the floor, as a share of its distance to the model.
	above := (eye.y - ground.height) / max(vmath.length(eye - ground.center), 1e-6)
	return math.smoothstep(f32(0), 0.15, above) * math.smoothstep(f32(-0.35), 0, up.y)
}

// How far away what stands around in a panorama is taken to be, in radii of the model.
@(private)
SURROUND :: 4.5

// The directions in which a panorama is seen along unit rays for the model to stand
// on its ground: to where a ray meets the floor or a sphere around it, from the
// point the panorama was taken. Not of unit length.
@(private)
grounded :: proc(ctx: ^Backdrop_Ctx, dx, dy, dz: Lanes) -> (x, y, z: Lanes) {
	if ctx.floor <= 0 || ctx.backdrop.vantage <= 0 {
		return dx, dy, dz
	}

	ground := ctx.backdrop.ground
	height := ctx.backdrop.vantage * ground.radius
	eye := ctx.eye - {ground.center.x, ground.height + height, ground.center.z}
	// The eye stays inside, however far it goes.
	from := vmath.dot(eye, eye)
	reach := max(SURROUND * ground.radius, 1.5 * math.sqrt(from))
	along := dx * eye.x + dy * eye.y + dz * eye.z
	t := simd.sqrt(along * along + (reach * reach - from)) - along
	down := simd.lanes_lt(dy, Lanes(0))
	t = simd.select(down, simd.min(t, Lanes(-height - eye.y) / dy), t)

	// Over to the panorama far away as the floor fades, both seen as unit vectors.
	hx, hy, hz := wide.normalize(dx * t + eye.x, dy * t + eye.y, dz * t + eye.z)
	return dx + (hx - dx) * ctx.floor, dy + (hy - dy) * ctx.floor, dz + (hz - dz) * ctx.floor
}

// How much of the light that comes off level ground the plain one reflects.
@(private)
PLAIN_ALBEDO :: 0.28

// Where the plain ground begins to pass into the haze at the horizon, and where it is
// lost in it, in radii of the model.
@(private)
HAZE :: [2]f32{3, 45}

// Directions round the horizon that its light is kept for.
@(private)
HORIZON :: 64

// The light round the horizon without its details, which would show as streaks on
// the ground.
@(private)
horizon_ring :: proc(environment: ^environments.Ibl) -> (ring: [HORIZON]vmath.Vec3) {
	BLUR :: 5
	for &light, i in ring {
		// The reverse of how plain_ground finds its place in the ring.
		quarter, part := i * 4 / HORIZON, f32(i * 4 % HORIZON) / HORIZON
		x, z := 1 - part, part
		switch quarter {
		case 1:
			x, z = -part, 1 - part
		case 2:
			x, z = part - 1, -part
		case 3:
			x, z = part, part - 1
		}
		light = environments.seen(environment, {x, 0.03, z})
	}
	for _ in 0 ..< 2 {
		sharp := ring
		for &light, i in ring {
			sum: vmath.Vec3
			for k in -BLUR ..= BLUR {
				sum += sharp[(i + k + HORIZON) % HORIZON]
			}
			light = sum / (2 * BLUR + 1)
		}
	}
	return ring
}

// Lays a plain ground over the lower half of a sky seen along unit rays.
@(private)
plain_ground :: proc(ctx: ^Backdrop_Ctx, dx, dy, dz: Lanes, light: ^[3]Lanes) {
	below := simd.lanes_lt(dy, Lanes(0))
	if simd.reduce_or(below) == 0 {
		return
	}

	ground := ctx.backdrop.ground
	height := (ctx.eye.y - ground.height) / ground.radius
	reach := simd.sqrt(dx * dx + dz * dz) * height / simd.max(-dy, Lanes(1e-5))
	haze := smooth(HAZE.x, HAZE.y, reach)
	// Once round is 0 to 4: along a square with its corners on the axes.
	along := dx / simd.max(simd.abs(dx) + simd.abs(dz), Lanes(1e-6))
	round := simd.select(simd.lanes_ge(dz, Lanes(0)), 1 - along, 3 + along)
	horizon: [3][POINTS]f32
	for at, lane in simd.to_array(round * (HORIZON / 4)) {
		i := int(at)
		light := mix(ctx.horizon[i % HORIZON], ctx.horizon[(i + 1) % HORIZON], at - f32(i))
		horizon[0][lane], horizon[1][lane], horizon[2][lane] = light.r, light.g, light.b
	}
	for c in 0 ..< 3 {
		near := Lanes(ctx.plain[c])
		color := near + (simd.from_array(horizon[c]) - near) * haze
		color = light[c] + (color - light[c]) * ctx.floor
		light[c] = simd.select(below, color, light[c])
	}
}

// What the rays through a row of points find on the floor.
@(private)
Floor_Points :: struct {
	seen:    #simd[POINTS]u32,
	reach:   Lanes, // from the middle, in radii of the model
	alpha:   Lanes, // how much of the floor shows
	contact: Lanes,
	hidden:  Lanes, // from the sun, times `alpha`
}

@(private)
floor_points :: proc(ctx: ^Backdrop_Ctx, ray: [3]Lanes) -> (points: Floor_Points, found: bool) {
	ground := ctx.backdrop.ground
	down := simd.lanes_lt(ray.y, Lanes(0))
	if simd.reduce_or(down) == 0 {
		return {}, false
	}

	t := Lanes(ground.height - ctx.eye.y) / ray.y
	hit := [3]Lanes {
		Lanes(ctx.eye.x) + ray.x * t,
		Lanes(ctx.eye.y) + ray.y * t,
		Lanes(ctx.eye.z) + ray.z * t,
	}

	from_x, from_z := hit.x - Lanes(ground.center.x), hit.z - Lanes(ground.center.z)
	reach := simd.sqrt(from_x * from_x + from_z * from_z) / Lanes(ground.radius)
	// The floor dissolves into the backdrop a few radii out.
	alpha := Lanes(ctx.floor) * (1 - smooth(0.9, 3.2, reach))
	seen := down & simd.lanes_gt(alpha, Lanes(0))
	if simd.reduce_or(seen) == 0 {
		return {}, false
	}

	contact: [POINTS]f32
	wanted: u32
	for lane in 0 ..< POINTS {
		if simd.extract(seen, lane) != 0 {
			contact[lane] = contact_at(
				ground,
				simd.extract(hit.x, lane),
				simd.extract(hit.z, lane),
			)
			wanted |= 1 << uint(lane)
		}
	}

	points = {seen, reach, alpha, simd.from_array(contact), 0}
	if ctx.shadow == nil {
		return points, true
	}

	m := ctx.shadow.view
	light: [4]Lanes
	for c in 0 ..< 4 {
		light[c] =
			Lanes(m[0][c]) * hit.x +
			Lanes(m[1][c]) * hit.y +
			Lanes(m[2][c]) * hit.z +
			Lanes(m[3][c])
	}

	// Empty texels hold the far plane, depth 0, so a receiver beyond it would
	// read as shadowed: keep the floor just in front.
	light.z = simd.max(light.z, Lanes(0.03))
	up := [3]Lanes{0, 1, 0}
	visible := shadows.soft_visibility_lanes(
		ctx.shadow,
		light,
		up,
		ctx.backdrop.sun_toward,
		wanted,
	)

	points.hidden = alpha * (1 - simd.from_array(visible))
	return points, true
}

// How much of the light on the floor the contact with the model leaves.
@(private)
open_share :: proc(contact: Lanes) -> Lanes {
	return 1 - 0.72 * contact
}

// Lays the floor, its contact shade and its cast shadow over `colors`.
@(private)
floor_lanes :: proc(ctx: ^Backdrop_Ctx, ray: [3]Lanes, colors: ^[3]Lanes) {
	points, found := floor_points(ctx, ray)
	if !found {
		return
	}

	pool := 1 - smooth(0, 2.2, points.reach)
	lit := (0.82 + 0.38 * pool) * open_share(points.contact)
	for c in 0 ..< 3 {
		surface := Lanes(ctx.tint[c]) * lit
		color := colors[c] + (surface - colors[c]) * points.alpha
		color *= 1 - Lanes(ctx.backdrop.shade[c]) * points.hidden
		colors[c] = simd.select(points.seen, color, colors[c])
	}
}

// How much of a panorama's light the model leaves on the ground, where it touches
// it and in its shadow. False if all of it everywhere.
@(private)
shade_lanes :: proc(ctx: ^Backdrop_Ctx, ray: [3]Lanes) -> (left: [3]Lanes, shaded: bool) {
	points: Floor_Points
	points, shaded = floor_points(ctx, ray)
	if !shaded {
		return {1, 1, 1}, false
	}

	open := 1 - (1 - open_share(points.contact)) * points.alpha
	for c in 0 ..< 3 {
		shown := open * (1 - Lanes(ctx.backdrop.shade[c]) * points.hidden)
		// From display values to light: to the power of about 2.2.
		light := shown * shown * simd.sqrt(simd.sqrt(shown))
		left[c] = simd.select(points.seen, light, Lanes(1))
	}
	return left, true
}
