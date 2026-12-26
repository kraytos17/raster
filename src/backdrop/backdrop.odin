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

@(private)
hdr_from_display :: proc(color: vmath.Vec3) -> vmath.Vec3 {
	result: vmath.Vec3
	for c in 0 ..< 3 {
		at := clamp(color[c], 0, DISPLAY_MAX) * (HDR_STEPS / DISPLAY_MAX)
		i := min(int(at), HDR_STEPS - 1)
		result[c] = math.lerp(hdr_table[i], hdr_table[i + 1], at - f32(i))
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
			lod := min(f32(1.5), f32(len(environment.specular.levels) - 1))
			light := environments.sample(&environment.specular, uv.x, uv.y, lod)
			// The curve the frame goes through, then display encoding.
			color: vmath.Vec3
			for c in 0 ..< 3 {
				x := light[c] * 0.85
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
	return mix({0.085, 0.092, 0.108}, {0.235, 0.250, 0.285}, t * t * (3 - 2 * t)) * vignette
}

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

// The scenery, display encoded, at POINTS pixels of row `y`, from `x0` on and
// SPACING apart.
@(private = "file")
scenery_points :: proc(ctx: ^Backdrop_Ctx, x0, y: int) -> (colors: [POINTS]vmath.Vec3) {
	ground := ctx.backdrop.ground
	width, height := ctx.fb.width, ctx.fb.height
	tint := floor_tint(ctx.backdrop.style)
	// Offset against the camera's jitter, as the geometry moves with it.
	ndc_y := 1 - (f32(y) + 0.5 - ctx.jitter.y) / f32(height) * 2
	shade: [POINTS]f32 // share of the floor at each point
	light: [4]simd.f32x8
	wanted: u32
	for lane in 0 ..< POINTS {
		ndc_x := (f32(x0 + lane * SPACING) + 0.5 - ctx.jitter.x) / f32(width) * 2 - 1
		ray := ctx.forward + ctx.right * ndc_x + ctx.up * ndc_y
		direction := vmath.normalize(ray)
		colors[lane] = sky_color(ctx, direction, {ndc_x, ndc_y})
		if ctx.floor <= 0 || ray.y >= 0 {
			continue
		}

		t := (ground.height - ctx.eye.y) / ray.y
		hit := ctx.eye + ray * t
		from := [2]f32{hit.x - ground.center.x, hit.z - ground.center.z}
		reach := math.sqrt(from.x * from.x + from.y * from.y) / ground.radius
		// The floor dissolves into the backdrop a few radii out.
		alpha := ctx.floor * (1 - math.smoothstep(f32(0.9), 3.2, reach))
		if alpha <= 0 {
			continue
		}

		pool := 1 - math.smoothstep(f32(0), 2.2, reach)
		surface := tint * (0.82 + 0.38 * pool)
		surface *= 1 - 0.72 * contact_at(ground, hit.x, hit.z)
		colors[lane] = mix(colors[lane], surface, alpha)
		shade[lane] = alpha
		if ctx.shadow != nil {
			clip := vmath.mul(ctx.shadow.view, vmath.Vec4{hit.x, hit.y, hit.z, 1})
			// Empty texels hold the far plane, depth 0, so a receiver beyond it
			// would read as shadowed: keep the floor just in front.
			clip.z = max(clip.z, 0.03)
			for c in 0 ..< 4 {
				light[c] = simd.replace(light[c], lane, clip[c])
			}
			wanted |= 1 << uint(lane)
		}
	}
	if wanted != 0 {
		up := [3]simd.f32x8{0, 1, 0}
		visible := shadows.soft_visibility_lanes(
			ctx.shadow,
			light,
			up,
			ctx.backdrop.sun_toward,
			wanted,
		)
		for lane in 0 ..< POINTS {
			if wanted & (1 << uint(lane)) != 0 {
				colors[lane] *= 1 - 0.45 * shade[lane] * (1 - visible[lane])
			}
		}
	}
	return colors
}

// R, G, B and an unused lane, so that a pixel is one vector operation.
@(private = "file")
Rgb :: #simd[4]f32

// A lattice point, ready for the frame: its linear HDR colour, and how much that
// changes over one step of the display.
@(private = "file")
Point :: struct {
	hdr, step: Rgb,
}

@(private = "file")
hdr_points :: proc(ctx: ^Backdrop_Ctx, x0, y: int) -> (points: [POINTS]Point) {
	for color, i in scenery_points(ctx, x0, y) {
		hdr := hdr_from_display(color)
		next := hdr_from_display(color + 1.0 / 255)
		points[i] = {
			hdr  = {hdr.x, hdr.y, hdr.z, 0},
			step = {next.x - hdr.x, next.y - hdr.y, next.z - hdr.z, 0},
		}
	}
	return points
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
				row: [POINTS]Point
				for &point, i in row {
					point = {
						hdr  = above[i].hdr + (below[i].hdr - above[i].hdr) * v,
						step = above[i].step + (below[i].step - above[i].step) * v,
					}
				}
				for dx in 0 ..< min(RUN, width - x0) {
					i, u := dx / SPACING, f32(dx % SPACING) / SPACING
					hdr := row[i].hdr + (row[i + 1].hdr - row[i].hdr) * u
					// A little noise hides the banding of slow gradients.
					seed := u32(x0 + dx) * 1973 + u32(y) * 9277
					seed = (seed << 13) ~ seed
					noise := f32((seed * (seed * seed * 15731 + 789221) + 1376312589) >> 24) / 255
					hdr += row[i].step * (noise - 0.5)
					at := (y * width + x0 + dx) * 3
					fb.hdr[at] = simd.extract(hdr, 0)
					fb.hdr[at + 1] = simd.extract(hdr, 1)
					fb.hdr[at + 2] = simd.extract(hdr, 2)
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
