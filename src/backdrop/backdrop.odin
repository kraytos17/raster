package backdrop

// The scenery behind a model: a studio or sky backdrop and a floor that catches
// its shadow. Drawn into the HDR plane before the geometry, so blended and
// transmissive surfaces composite over it.

import "core:math"
import "core:simd"
import "src:camera"
import clr "src:color"
import environments "src:environment"
import "src:executor"
import "src:framebuffer"
import "src:gltf"
import "src:pbr"
import shadows "src:shadow"
import "src:tiled"
import "src:vmath"
import "src:wide"

Style :: enum {
	Studio,
	Sky, // the lighting environment, softened
	Night,
}

@(private = "file")
CONTACT_SIZE :: 192

// The floor under a scene: where it is and how much of the sky each point of it
// is denied by the geometry standing on it.
Ground :: struct {
	center:  vmath.Vec3, // of the scene bounds
	radius:  f32, // of the sphere around the bounds
	height:  f32, // world y of the floor
	contact: []f32, // CONTACT_SIZE squared, 0 open to 1 covered
	span:    f32, // world width the contact grid covers
}

bounds :: proc(submeshes: []gltf.Submesh) -> (mins, maxs: vmath.Vec3) {
	mins, maxs = max(f32), min(f32)
	for sub in submeshes {
		for p in sub.mesh.positions {
			for c in 0 ..< 3 {
				mins[c] = min(mins[c], p[c])
				maxs[c] = max(maxs[c], p[c])
			}
		}
	}
	return mins, maxs
}

ground_init :: proc(submeshes: []gltf.Submesh, allocator := context.allocator) -> Ground {
	mins, maxs := bounds(submeshes)
	extent := maxs - mins
	ground := Ground {
		center  = (mins + maxs) * 0.5,
		radius  = max(vmath.length(extent) * 0.5, 1e-4),
		height  = mins.y,
		contact = make([]f32, CONTACT_SIZE * CONTACT_SIZE, allocator),
	}

	ground.span = max(extent.x, extent.z) * 1.6 + ground.radius * 0.2
	// Look up from the floor: each cell keeps the lowest surface above it.
	falloff := ground.radius * 0.16
	scale := f32(CONTACT_SIZE) / ground.span
	origin := vmath.Vec2(ground.center.xz) - ground.span * 0.5
	for sub in submeshes {
		mesh := sub.mesh
		for i := 0; i + 2 < len(mesh.indices); i += 3 {
			corners: [3]vmath.Vec3
			cells: [3]vmath.Vec2
			for k in 0 ..< 3 {
				corners[k] = mesh.positions[mesh.indices[i + k]]
				cells[k] = (vmath.Vec2(corners[k].xz) - origin) * scale
			}

			occlusion := proc(height, falloff: f32) -> f32 {
				return math.exp(-max(height, 0) / falloff)
			}

			low := min(corners[0].y, corners[1].y, corners[2].y)
			if occlusion(low - ground.height, falloff) < 0.02 {
				continue
			}

			a, b, c := cells[0], cells[1], cells[2]
			area := (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
			x0 := clamp(int(min(a.x, b.x, c.x)), 0, CONTACT_SIZE - 1)
			x1 := clamp(int(max(a.x, b.x, c.x)), 0, CONTACT_SIZE - 1)
			y0 := clamp(int(min(a.y, b.y, c.y)), 0, CONTACT_SIZE - 1)
			y1 := clamp(int(max(a.y, b.y, c.y)), 0, CONTACT_SIZE - 1)
			for y in y0 ..= y1 {
				for x in x0 ..= x1 {
					p := vmath.Vec2{f32(x) + 0.5, f32(y) + 0.5}
					height := low
					// A triangle smaller than a cell covers it at its lowest.
					if (x1 > x0 || y1 > y0) && abs(area) > 1e-6 {
						u := ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
						v := ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
						w := 1 - u - v
						if min(u, v, w) < 0 {
							continue
						}
						height = u * corners[0].y + v * corners[1].y + w * corners[2].y
					}

					cell := &ground.contact[y * CONTACT_SIZE + x]
					cell^ = max(cell^, occlusion(height - ground.height, falloff))
				}
			}
		}
	}

	// Three box blurs each way come close to a Gaussian.
	line: [CONTACT_SIZE]f32
	BLUR :: 5
	for _ in 0 ..< 3 {
		for axis in 0 ..< 2 {
			step, stride := 1, CONTACT_SIZE
			if axis == 1 {
				step, stride = CONTACT_SIZE, 1
			}
			for row in 0 ..< CONTACT_SIZE {
				for i in 0 ..< CONTACT_SIZE {
					line[i] = ground.contact[row * stride + i * step]
				}
				for i in 0 ..< CONTACT_SIZE {
					sum: f32
					for k in -BLUR ..= BLUR {
						sum += line[clamp(i + k, 0, CONTACT_SIZE - 1)]
					}
					ground.contact[row * stride + i * step] = sum / (2 * BLUR + 1)
				}
			}
		}
	}
	return ground
}

ground_destroy :: proc(ground: ^Ground, allocator := context.allocator) {
	delete(ground.contact, allocator)
	ground^ = {}
}

@(private = "file")
contact_at :: proc(ground: ^Ground, x, z: f32) -> f32 {
	scale := f32(CONTACT_SIZE) / ground.span
	gx := (x - (ground.center.x - ground.span * 0.5)) * scale - 0.5
	gy := (z - (ground.center.z - ground.span * 0.5)) * scale - 0.5
	// Written so that the NaN of an overflowing scene falls outside too.
	if !(gx >= 0 && gy >= 0 && gx < CONTACT_SIZE - 1 && gy < CONTACT_SIZE - 1) {
		return 0
	}

	ix, iy := int(gx), int(gy)
	fx, fy := gx - f32(ix), gy - f32(iy)
	row := iy * CONTACT_SIZE + ix
	top := math.lerp(ground.contact[row], ground.contact[row + 1], fx)
	bottom := math.lerp(
		ground.contact[row + CONTACT_SIZE],
		ground.contact[row + CONTACT_SIZE + 1],
		fx,
	)
	return math.lerp(top, bottom, fy)
}

Scenery :: struct {
	style:       Style,
	environment: ^environments.Ibl, // nil falls back to Studio
	ground:      ^Ground, // nil = no floor
	sun_toward:  vmath.Vec3,
	shade:       vmath.Vec3, // the part of the floor's display value its shadow takes
}

// The shade that suits the studio.
STUDIO_SHADE :: vmath.Vec3{0.45, 0.45, 0.45}

// The shade on level ground that gets `radiance` from a directional light, and the
// rest of its light from the surroundings.
sun_shade :: proc(
	radiance, toward: vmath.Vec3,
	environment: ^environments.Ibl,
) -> (
	shade: vmath.Vec3,
) {
	up := pbr.octahedral_encode({0, 1, 0})
	sky := environments.sample(&environment.irradiance, up.x, up.y, 0)
	for c in 0 ..< 3 {
		direct := radiance[c] * max(toward.y, 0) / math.PI
		if direct > 0 {
			shade[c] = 1 - math.pow(sky[c] / (sky[c] + direct), 1 / 2.2)
		}
	}
	return shade
}

@(private = "file")
BAND_ROWS :: 8

// The scenery is smooth, so it is worked out at every second pixel of each axis
// and interpolated between.
@(private = "file")
SPACING :: 2

@(private = "file")
POINTS :: 8

// Pixels that POINTS points span; the last point is the next run's first.
@(private = "file")
RUN :: (POINTS - 1) * SPACING

@(private = "file")
Backdrop_Ctx :: struct {
	fb:                 ^framebuffer.Framebuffer,
	backdrop:           Scenery,
	shadow:             ^shadows.Soft, // nil = no cast shadow
	eye:                vmath.Vec3,
	forward, right, up: vmath.Vec3, // right and up span the view plane at depth 1
	floor:              f32, // how much of the floor shows, 0 to 1
	jitter:             [2]f32, // the camera's, in pixels
}

// How much of the floor a view shows. It fades out, with its shadow, as the eye
// sinks to floor level, and once the view tips far enough over the top that the
// floor would hang like a ceiling. `up` is the view's up vector.
@(private)
floor_strength :: proc(eye, up: vmath.Vec3, ground: ^Ground) -> f32 {
	// Height of the eye over the floor, as a share of its distance to the model.
	above := (eye.y - ground.height) / max(vmath.length(eye - ground.center), 1e-6)
	return math.smoothstep(f32(0), 0.15, above) * math.smoothstep(f32(-0.35), 0, up.y)
}

// The brightest display value scenery is given; the curve has no inverse at 1.
@(private = "file")
DISPLAY_MAX :: 0.98

@(private = "file")
HDR_STEPS :: 1024

// hdr_exact at HDR_STEPS even steps of 0..DISPLAY_MAX: it is too slow to run
// for every pixel.
@(private = "file")
hdr_table: [HDR_STEPS + 1]f32

@(private = "file", init)
hdr_table_init :: proc "contextless" () {
	for &value, i in hdr_table {
		value = hdr_exact(f32(i) * DISPLAY_MAX / HDR_STEPS)
	}
}

// Display value (sRGB 0..1) to the linear HDR value the tonemap curve maps to
// it, so scenery comes out the colour it was chosen as.
@(private)
hdr_exact :: proc "contextless" (v: f32) -> f32 {
	d := v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4)
	// Solves d = x(2.51x + 0.03) / (x(2.43x + 0.59) + 0.14) for x >= 0.
	a := 2.51 - 2.43 * d
	b := 0.03 - 0.59 * d
	return (-b + math.sqrt(b * b + 4 * a * 0.14 * d)) / (2 * a)
}

// The table read at `at` entries, and its slope there per entry.
@(private)
hdr_at :: #force_inline proc(at: f32) -> (value, slope: f32) {
	i := min(int(at), HDR_STEPS - 1)
	slope = hdr_table[i + 1] - hdr_table[i]
	return hdr_table[i] + slope * (at - f32(i)), slope
}

@(private)
hdr_from_display :: proc(color: vmath.Vec3) -> vmath.Vec3 {
	result: vmath.Vec3
	for c in 0 ..< 3 {
		result[c], _ = hdr_at(clamp(color[c], 0, DISPLAY_MAX) * (HDR_STEPS / DISPLAY_MAX))
	}
	return result
}

@(private = "file")
mix :: proc(a, b: vmath.Vec3, t: f32) -> vmath.Vec3 {
	return a + (b - a) * t
}

// The colour behind the scene along a unit direction, display encoded.
@(private = "file")
sky_color :: proc(ctx: ^Backdrop_Ctx, direction: vmath.Vec3, screen: vmath.Vec2) -> vmath.Vec3 {
	// Darkens toward the corners of the view.
	vignette := 1 - 0.35 * clamp(vmath.dot(screen, screen) * 0.5, 0, 1)
	switch ctx.backdrop.style {
	case .Sky:
		if environment := ctx.backdrop.environment; environment != nil {
			uv := pbr.octahedral_encode(direction)
			light: vmath.Vec3
			scale: f32 = 1
			if len(environment.backdrop.levels) > 0 {
				light = environments.sample(&environment.backdrop, uv.x, uv.y, 0)
			} else {
				// The lighting's own map, slightly blurred and dimmed.
				lod := min(f32(1.5), f32(len(environment.specular.levels) - 1))
				light = environments.sample(&environment.specular, uv.x, uv.y, lod)
				scale = 0.85
			}

			// The curve the frame goes through, then display encoding.
			color: vmath.Vec3
			for c in 0 ..< 3 {
				x := light[c] * scale
				mapped := clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)
				color[c] = f32(clr.encode_byte(mapped)) / 255
			}
			return color * (0.75 + 0.25 * vignette)
		}
	case .Night:
		t := clamp(direction.y * 1.4 + 0.45, 0, 1)
		base := mix({0.020, 0.022, 0.035}, {0.070, 0.085, 0.140}, t)
		glow := math.pow(1 - clamp(abs(direction.y + 0.02), 0, 1), 8)
		return (base + vmath.Vec3{0.10, 0.07, 0.14} * glow) * vignette
	case .Studio:
	}

	t := clamp(direction.y * 1.1 + 0.55, 0, 1)
	return mix(STUDIO_LOW, STUDIO_HIGH, t * t * (3 - 2 * t)) * vignette
}

// The studio sweep, from the floor's side of the view to the top.
@(private = "file")
STUDIO_LOW := vmath.Vec3{0.085, 0.092, 0.108}

@(private = "file")
STUDIO_HIGH := vmath.Vec3{0.235, 0.250, 0.285}

@(private = "file")
floor_tint :: proc(style: Style) -> vmath.Vec3 {
	switch style {
	case .Studio:
		return {0.205, 0.215, 0.240}
	case .Sky:
		return {0.46, 0.44, 0.42}
	case .Night:
		return {0.075, 0.080, 0.125}
	}
	return {}
}

// One value for each point of a run.
@(private = "file")
Lanes :: #simd[POINTS]f32

// math.smoothstep across the lanes.
@(private = "file")
smooth :: #force_inline proc(edge0, edge1: f32, x: Lanes) -> Lanes {
	t := simd.clamp((x - Lanes(edge0)) / Lanes(edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
}

// sky_color of the rays through one row of points.
@(private = "file")
sky_lanes :: proc(
	ctx: ^Backdrop_Ctx,
	ray: [3]Lanes,
	ndc_x: Lanes,
	ndc_y: f32,
) -> (
	colors: [3]Lanes,
) {
	dx, dy, dz := wide.normalize(ray.x, ray.y, ray.z)
	if ctx.backdrop.style == .Studio {
		vignette := 1 - 0.35 * simd.clamp((ndc_x * ndc_x + Lanes(ndc_y * ndc_y)) * 0.5, 0, 1)
		t := simd.clamp(dy * 1.1 + 0.55, 0, 1)
		s := t * t * (3 - 2 * t)
		for c in 0 ..< 3 {
			low, high := STUDIO_LOW[c], STUDIO_HIGH[c]
			colors[c] = (Lanes(low) + Lanes(high - low) * s) * vignette
		}
		return colors
	}

	// The other styles sample or raise to powers: one ray at a time.
	x, y, z := simd.to_array(dx), simd.to_array(dy), simd.to_array(dz)
	screen_x := simd.to_array(ndc_x)
	out: [3][POINTS]f32
	for lane in 0 ..< POINTS {
		color := sky_color(ctx, {x[lane], y[lane], z[lane]}, {screen_x[lane], ndc_y})
		for c in 0 ..< 3 {
			out[c][lane] = color[c]
		}
	}
	for c in 0 ..< 3 {
		colors[c] = simd.from_array(out[c])
	}
	return colors
}

// Lays the floor, its contact shade and its cast shadow over `colors`.
@(private = "file")
floor_lanes :: proc(ctx: ^Backdrop_Ctx, ray: [3]Lanes, colors: ^[3]Lanes) {
	ground := ctx.backdrop.ground
	down := simd.lanes_lt(ray.y, Lanes(0))
	if simd.reduce_or(down) == 0 {
		return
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
		return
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

	pool := 1 - smooth(0, 2.2, reach)
	lit := (0.82 + 0.38 * pool) * (1 - 0.72 * simd.from_array(contact))
	tint := floor_tint(ctx.backdrop.style)
	for c in 0 ..< 3 {
		surface := Lanes(tint[c]) * lit
		colors[c] = simd.select(seen, colors[c] + (surface - colors[c]) * alpha, colors[c])
	}
	if ctx.shadow == nil {
		return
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

	hidden := alpha * (1 - simd.from_array(visible))
	for c in 0 ..< 3 {
		shaded := 1 - Lanes(ctx.backdrop.shade[c]) * hidden
		colors[c] = simd.select(seen, colors[c] * shaded, colors[c])
	}
}

// The scenery, display encoded, at POINTS pixels of row `y`, from `x0` on and
// SPACING apart.
@(private = "file")
scenery_points :: proc(ctx: ^Backdrop_Ctx, x0, y: int) -> (colors: [3]Lanes) {
	width, height := ctx.fb.width, ctx.fb.height
	// Offset against the camera's jitter, as the geometry moves with it.
	ndc_y := 1 - (f32(y) + 0.5 - ctx.jitter.y) / f32(height) * 2
	column: [POINTS]f32
	for &value, lane in column {
		value = f32(x0 + lane * SPACING) + 0.5
	}

	ndc_x := (simd.from_array(column) - Lanes(ctx.jitter.x)) / Lanes(f32(width)) * 2 - 1
	ray: [3]Lanes
	for c in 0 ..< 3 {
		ray[c] = Lanes(ctx.forward[c] + ctx.up[c] * ndc_y) + Lanes(ctx.right[c]) * ndc_x
	}

	colors = sky_lanes(ctx, ray, ndc_x, ndc_y)
	if ctx.floor > 0 {
		floor_lanes(ctx, ray, &colors)
	}
	return colors
}

// A run of lattice points ready for the frame, a channel at a time: their linear
// HDR colour, and how much it changes over one step of the display.
@(private = "file")
Points :: struct {
	hdr, step: [3]Lanes,
}

// The pixels between the points of a run, two for each.
@(private = "file")
Pixels :: #simd[POINTS * SPACING]f32

// The values at the pixels of a run: a point's own, then halfway to the next.
@(private = "file")
spread :: #force_inline proc(v: Lanes) -> Pixels {
	at := simd.swizzle(v, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7)
	after := simd.swizzle(v, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 7)
	return (at + after) * 0.5
}

@(private = "file")
hdr_points :: proc(ctx: ^Backdrop_Ctx, x0, y: int) -> (points: Points) {
	colors := scenery_points(ctx, x0, y)
	for c in 0 ..< 3 {
		at := simd.to_array(simd.clamp(colors[c], 0, DISPLAY_MAX) * (HDR_STEPS / DISPLAY_MAX))
		value, slope: [POINTS]f32
		for lane in 0 ..< POINTS {
			value[lane], slope[lane] = hdr_at(at[lane])
		}

		points.hdr[c] = simd.from_array(value)
		// One display step is this many table entries.
		points.step[c] = simd.from_array(slope) * (HDR_STEPS / DISPLAY_MAX / 255)
	}
	return points
}

// Noise of -0.5..0.5 for the pixels of a run that starts at (x0, y).
@(private = "file")
dither :: #force_inline proc(x0, y: int) -> Pixels {
	Bits :: #simd[POINTS * SPACING]u32
	offset := Bits{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	seed := (Bits(u32(x0)) + offset) * Bits(1973) + Bits(u32(y) * 9277)
	seed = simd.bit_xor(simd.shl_masked(seed, Bits(13)), seed)
	hash := seed * (seed * seed * Bits(15731) + Bits(789221)) + Bits(1376312589)
	return Pixels(simd.shr_masked(hash, Bits(24))) / 255 - 0.5
}

@(private = "file")
backdrop_band :: proc(ctx: ^Backdrop_Ctx, band: int) {
	fb := ctx.fb
	width := fb.width
	top := band * BAND_ROWS
	bottom := min(top + BAND_ROWS, fb.height)
	for x0 := 0; x0 < width; x0 += RUN {
		below := hdr_points(ctx, x0, top)
		for y0 := top; y0 < bottom; y0 += SPACING {
			above := below
			below = hdr_points(ctx, x0, y0 + SPACING)
			for y in y0 ..< min(y0 + SPACING, bottom) {
				v := f32(y - y0) / SPACING
				// A little noise hides the banding of slow gradients.
				noise := dither(x0, y)
				out: [3][POINTS * SPACING]f32
				for c in 0 ..< 3 {
					hdr := above.hdr[c] + (below.hdr[c] - above.hdr[c]) * v
					step := above.step[c] + (below.step[c] - above.step[c]) * v
					out[c] = simd.to_array(spread(hdr) + spread(step) * noise)
				}
				for dx in 0 ..< min(RUN, width - x0) {
					at := (y * width + x0 + dx) * 3
					fb.hdr[at], fb.hdr[at + 1], fb.hdr[at + 2] = out[0][dx], out[1][dx], out[2][dx]
				}
			}
		}
	}
	for &depth in fb.depth[top * width:bottom * width] {
		depth = 0
	}
}

// Fills the HDR plane of `fb` with the scenery seen by `cam` and clears its
// depth. The floor takes the renderer's soft shadow map when that was rendered.
draw :: proc(
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	renderer: ^tiled.Renderer,
	backdrop: Scenery,
) {
	direction, world_up := camera.direction(cam)
	right := vmath.normalize(vmath.cross(direction, world_up))
	up := vmath.cross(right, direction)
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	half := math.tan(fov_y / 2)
	ctx := Backdrop_Ctx {
		fb       = fb,
		backdrop = backdrop,
		shadow   = &renderer.state.soft_shadow if renderer.state.use_soft_shadow else nil,
		eye      = cam.position,
		forward  = direction,
		right    = right * (half * f32(fb.width) / f32(fb.height)),
		up       = up * half,
		jitter   = cam.jitter,
	}
	if backdrop.ground != nil {
		ctx.floor = floor_strength(cam.position, world_up, backdrop.ground)
	}

	bands := (fb.height + BAND_ROWS - 1) / BAND_ROWS
	executor.execute(Backdrop_Ctx, &renderer.state.executor, bands, &ctx, backdrop_band)
}
