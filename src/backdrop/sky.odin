package backdrop

// The colour behind the scene.

import "core:math"
import "core:simd"
import clr "src:color"
import environments "src:environment"
import "src:vmath"
import "src:wide"

// The brightest display value scenery is given; the curve has no inverse at 1.
@(private)
DISPLAY_MAX :: 0.98

@(private)
HDR_STEPS :: 1024

// hdr_exact at HDR_STEPS even steps of 0..DISPLAY_MAX: it is too slow to run
// for every pixel.
@(private)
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
	return clr.aces_inverse(clr.to_linear(v))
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

@(private)
mix :: proc(a, b: vmath.Vec3, t: f32) -> vmath.Vec3 {
	return a + (b - a) * t
}

// The night sky along a direction so high, display encoded.
@(private)
night_color :: proc(y: f32) -> vmath.Vec3 {
	t := clamp(y * 1.4 + 0.45, 0, 1)
	base := mix({0.020, 0.022, 0.035}, {0.070, 0.085, 0.140}, t)
	glow := math.pow(1 - clamp(abs(y + 0.02), 0, 1), 8)
	return base + vmath.Vec3{0.10, 0.07, 0.14} * glow
}

// The studio sweep, from the floor's side of the view to the top.
@(private)
STUDIO_LOW := vmath.Vec3{0.085, 0.092, 0.108}

@(private)
STUDIO_HIGH := vmath.Vec3{0.235, 0.250, 0.285}

// The floor's display colour.
@(private, rodata)
FLOOR_TINT := [Style]vmath.Vec3 {
	.Studio = {0.205, 0.215, 0.240},
	.Sky    = {0.46, 0.44, 0.42},
	.Night  = {0.075, 0.080, 0.125},
}

// One value for each point of a run.
@(private)
Lanes :: #simd[POINTS]f32

// math.smoothstep across the lanes.
@(private)
smooth :: #force_inline proc(edge0, edge1: f32, x: Lanes) -> Lanes {
	t := simd.clamp((x - Lanes(edge0)) / Lanes(edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
}

// The colour behind the scene along the rays through one row of points, display
// encoded.
@(private)
sky_lanes :: proc(
	ctx: ^Backdrop_Ctx,
	ray: [3]Lanes,
	ndc_x: Lanes,
	ndc_y: f32,
) -> (
	colors: [3]Lanes,
) {
	dx, dy, dz := wide.normalize(ray.x, ray.y, ray.z)
	// Darkens toward the corners of the view.
	vignette := 1 - 0.35 * simd.clamp((ndc_x * ndc_x + Lanes(ndc_y * ndc_y)) * 0.5, 0, 1)
	#partial switch ctx.kind {
	case .Sky_Map:
		environment := ctx.backdrop.environment
		// The lighting's own map, slightly blurred and dimmed.
		u, v := wide.octahedral_encode(dx, dy, dz)
		lod := min(f32(1.5), f32(len(environment.specular.levels) - 1))
		light := environments.sample8(&environment.specular, u, v, Lanes(lod))
		for c in 0 ..< 3 {
			// The curve the frame goes through, then display encoding.
			x := light[c] * 0.85
			mapped := clr.aces(x)
			colors[c] = clr.encode_lanes(mapped) / 255 * (0.75 + 0.25 * vignette)
		}
		return colors
	case .Night:
		out: [3][POINTS]f32
		for y, lane in simd.to_array(dy) {
			color := night_color(y)
			out.r[lane], out.g[lane], out.b[lane] = color.r, color.g, color.b
		}
		for c in 0 ..< 3 {
			colors[c] = simd.from_array(out[c]) * vignette
		}
		return colors
	}

	t := simd.clamp(dy * 1.1 + 0.55, 0, 1)
	s := t * t * (3 - 2 * t)
	for c in 0 ..< 3 {
		low, high := STUDIO_LOW[c], STUDIO_HIGH[c]
		colors[c] = (Lanes(low) + Lanes(high - low) * s) * vignette
	}
	return colors
}
