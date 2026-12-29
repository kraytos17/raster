package backdrop

// Drawing the scenery into a frame, a band at a time.

import "core:math"
import "core:simd"
import "core:slice"
import "src:camera"
import environments "src:environment"
import "src:executor"
import "src:framebuffer"
import shadows "src:shadow"
import "src:vmath"
import "src:wide"

// The rays through POINTS pixels of row `y`, from `x0` on and `spacing` apart, and
// where they are on the screen, -1 to 1.
@(private)
rays :: proc(
	ctx: ^Backdrop_Ctx,
	x0, y, spacing: int,
) -> (
	ray: [3]Lanes,
	ndc_x: Lanes,
	ndc_y: f32,
) {
	width, height := ctx.fb.width, ctx.fb.height
	// Offset against the camera's jitter, as the geometry moves with it.
	ndc_y = 1 - (f32(y) + 0.5 - ctx.jitter.y) / f32(height) * 2
	column := Lanes{0, 1, 2, 3, 4, 5, 6, 7} * f32(spacing) + (f32(x0) + 0.5)
	ndc_x = (column - Lanes(ctx.jitter.x)) / Lanes(f32(width)) * 2 - 1
	for c in 0 ..< 3 {
		ray[c] = Lanes(ctx.forward[c] + ctx.up[c] * ndc_y) + Lanes(ctx.right[c]) * ndc_x
	}
	return ray, ndc_x, ndc_y
}

// The scenery, display encoded, at POINTS pixels of row `y`, from `x0` on and
// SPACING apart.
@(private)
scenery_points :: proc(ctx: ^Backdrop_Ctx, x0, y: int) -> (colors: [3]Lanes) {
	ray, ndc_x, ndc_y := rays(ctx, x0, y, SPACING)
	colors = sky_lanes(ctx, ray, ndc_x, ndc_y)
	if ctx.floor > 0 {
		floor_lanes(ctx, ray, &colors)
	}
	return colors
}

// A run of lattice points ready for the frame, a channel at a time: their linear
// HDR colour, and how much it changes over one step of the display.
@(private)
Points :: struct {
	hdr, step: [3]Lanes,
}

// The pixels between the points of a run, two for each.
@(private)
Pixels :: #simd[POINTS * SPACING]f32

// The values at the pixels of a run: a point's own, then halfway to the next.
@(private)
spread :: #force_inline proc(v: Lanes) -> Pixels {
	at := simd.swizzle(v, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7)
	after := simd.swizzle(v, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 7)
	return (at + after) * 0.5
}

@(private)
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
@(private)
dither :: #force_inline proc(x0, y: int) -> Pixels {
	Bits :: #simd[POINTS * SPACING]u32
	offset := Bits{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	seed := (Bits(u32(x0)) + offset) * Bits(1973) + Bits(u32(y) * 9277)
	seed = simd.bit_xor(simd.shl_masked(seed, Bits(13)), seed)
	hash := seed * (seed * seed * Bits(15731) + Bits(789221)) + Bits(1376312589)
	return Pixels(simd.shr_masked(hash, Bits(24))) / 255 - 0.5
}

// Whether surfaces hide all of the pixels from `left` to `right` and `top` to `bottom`.
@(private)
hidden :: proc(ctx: ^Backdrop_Ctx, left, right, top, bottom: int) -> bool {
	if !ctx.behind {
		return false
	}
	for y in top ..< bottom {
		for depth in ctx.fb.depth[y * ctx.fb.width + left:][:right - left] {
			if depth == 0 {
				return false
			}
		}
	}
	return true
}

@(private)
backdrop_band :: proc(ctx: ^Backdrop_Ctx, top, bottom: int) {
	fb := ctx.fb
	width := fb.width
	for x0 := 0; x0 < width; x0 += RUN {
		if hidden(ctx, x0, min(x0 + RUN, width), top, bottom) {
			continue
		}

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
					if ctx.behind && fb.depth[y * width + x0 + dx] != 0 {
						continue
					}

					at := y * width + x0 + dx
					fb.hdr[at] = {out[0][dx], out[1][dx], out[2][dx]}
				}
			}
		}
	}
	if !ctx.behind && fb.depth != nil {
		slice.fill(fb.depth[top * width:bottom * width], 0)
	}
}

// The brightest light a panorama puts in the frame, which shows as white. A sun's
// thousands would flood what glass and bloom spread out.
@(private)
PANORAMA_MAX :: 4

// Pixels of a row that a panorama is drawn in at a time.
@(private)
CHUNK :: 128

// backdrop_band for a panorama. It has detail, so it is looked up at every pixel;
// only the shade on its ground is worked out at every second one.
@(private)
panorama_band :: proc(ctx: ^Backdrop_Ctx, top, bottom: int) {
	fb := ctx.fb
	width := fb.width
	for left := 0; left < width; left += CHUNK {
		right := min(left + CHUNK, width)
		if hidden(ctx, left, right, top, bottom) {
			continue
		}

		// Points up to the one after the last pixel.
		shade: [BAND_ROWS / SPACING + 1][3][CHUNK / SPACING + POINTS]f32
		shaded := false
		if ctx.floor > 0 {
			for &row, i in shade {
				for x := left; x <= right; x += POINTS * SPACING {
					ray, _, _ := rays(ctx, x, top + i * SPACING, SPACING)
					light, any_shade := shade_lanes(ctx, ray)
					shaded ||= any_shade
					for c in 0 ..< 3 {
						(^[POINTS]f32)(&row[c][(x - left) / SPACING])^ = simd.to_array(light[c])
					}
				}
			}
		}
		for y in top ..< bottom {
			row := (y - top) / SPACING
			down := f32((y - top) % SPACING) / SPACING
			for x := left; x < right; x += POINTS {
				if hidden(ctx, x, min(x + POINTS, right), y, y + 1) {
					continue
				}

				ray, ndc_x, ndc_y := rays(ctx, x, y, 1)
				dx, dy, dz := grounded(ctx, wide.normalize(ray.x, ray.y, ray.z))
				light := environments.seen8(ctx.backdrop.environment, dx, dy, dz)
				if ctx.floor > 0 && ctx.backdrop.vantage <= 0 {
					plain_ground(ctx, dx, dy, dz, &light)
				}

				// Darkens toward the corners of the view, and hides the banding of
				// slow gradients with a little noise.
				corner := simd.clamp((ndc_x * ndc_x + Lanes(ndc_y * ndc_y)) * 0.5, 0, 1)
				vignette := 1 - 0.0875 * corner
				noise := simd.swizzle(dither(x, y), 0, 1, 2, 3, 4, 5, 6, 7)
				scale := vignette * vignette * (1 + noise * (2.2 / 255))
				out: [3][POINTS]f32
				for c in 0 ..< 3 {
					color := simd.min(light[c], Lanes(PANORAMA_MAX)) * scale
					if shaded {
						at := (x - left) / SPACING
						above := simd.from_array((^[POINTS]f32)(&shade[row][c][at])^)
						below := simd.from_array((^[POINTS]f32)(&shade[row + 1][c][at])^)
						between := above + (below - above) * down
						here := simd.swizzle(between, 0, 0, 1, 1, 2, 2, 3, 3)
						next := simd.swizzle(between, 0, 1, 1, 2, 2, 3, 3, 4)
						color *= (here + next) * 0.5
					}
					out[c] = simd.to_array(color)
				}
				for i in 0 ..< min(POINTS, right - x) {
					if ctx.behind && fb.depth[y * width + x + i] != 0 {
						continue
					}

					at := y * width + x + i
					fb.hdr[at] = {out[0][i], out[1][i], out[2][i]}
				}
			}
		}
	}
	if !ctx.behind && fb.depth != nil {
		slice.fill(fb.depth[top * width:bottom * width], 0)
	}
}

// Fills the HDR plane of `fb` with the scenery seen by `cam` and clears its
// depth. With `behind` it goes only where that depth shows no surface, and the depth
// stays; it is then taken from `cache` if one is given. The floor takes the shadow of
// `soft_shadow` if given.
draw :: proc(
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	workers: ^executor.Executor,
	soft_shadow: ^shadows.Soft,
	backdrop: Scenery,
	behind := false,
	cache: ^Cache = nil,
) {
	direction, world_up := camera.direction(cam)
	right := vmath.normalize(vmath.cross(direction, world_up))
	up := vmath.cross(right, direction)
	fov_y, _, _ := camera.lens(cam)
	half := math.tan(fov_y / 2)
	ctx := Backdrop_Ctx {
		fb       = fb,
		backdrop = backdrop,
		shadow   = soft_shadow,
		eye      = cam.position,
		forward  = direction,
		right    = right * (half * f32(fb.width) / f32(fb.height)),
		up       = up * half,
		jitter   = cam.jitter,
		behind   = behind,
		kind     = kind_of(backdrop),
	}

	panorama := ctx.kind == .Panorama
	if backdrop.ground != nil {
		ctx.floor = floor_strength(cam.position, world_up, backdrop.ground)
		ctx.tint = FLOOR_TINT[backdrop.style]
	}
	if panorama && backdrop.ground != nil && backdrop.vantage <= 0 {
		ctx.horizon = horizon_ring(backdrop.environment)
		up := vmath.octahedral_encode({0, 1, 0})
		sky := environments.sample(&backdrop.environment.irradiance, up.x, up.y, 0)
		for c in 0 ..< 3 {
			// The shade tells how much brighter it is in the sun.
			ctx.plain[c] = PLAIN_ALBEDO * sky[c] / math.pow(1 - backdrop.shade[c], 2.2)
		}
	}

	draw_band := panorama_band if panorama else backdrop_band
	if behind && cache != nil && draw_kept(&ctx, cache, workers, draw_band) {
		return
	}
	executor.execute_rows(Backdrop_Ctx, workers, fb.height, BAND_ROWS, &ctx, draw_band, true)
}
