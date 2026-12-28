package tiled

// Bloom: light brighter than white bleeds into its surroundings. The excess is
// taken at half size, filtered down a pyramid and back up, and added to the HDR
// plane. Call it before the tone curve.

import "core:simd"
import "src:executor"
import "src:framebuffer"
import "src:logs"

// R, G, B and an unused lane.
@(private = "file")
Rgb :: #simd[4]f32

// Widest half-size level: that of the largest supersampled frame.
@(private = "file")
MAX_LINE :: 4096

@(private = "file")
LEVELS :: 5

@(private = "file")
BAND_ROWS :: 8

// Brightness where the bleeding starts, easing in over KNEE on each side.
@(private = "file")
THRESHOLD :: f32(1)

@(private = "file")
KNEE :: f32(0.5)

// How much of the pyramid is added back.
@(private = "file")
STRENGTH :: f32(0.06)

// Keeps a single runaway value from swamping the picture.
@(private = "file")
INPUT_MAX :: f32(100)

// The pyramid's levels, halving from half size, reused between frames.
Bloom_Buffers :: struct {
	levels: [LEVELS][dynamic]Rgb,
}

bloom_destroy :: proc(buffers: ^Bloom_Buffers) {
	for &level in buffers.levels {
		delete(level)
	}
	buffers^ = {}
}

@(private = "file")
Stage :: enum {
	Extract,
	Down,
	Up,
	Apply,
}

@(private = "file")
Bloom_Ctx :: struct {
	fb:      ^framebuffer.Framebuffer,
	buffers: ^Bloom_Buffers,
	sizes:   [LEVELS][2]int,
	stage:   Stage,
	level:   int, // written by Down and Up
}

// Adds the glow of what is brighter than white to `fb.hdr`. A frame without an
// HDR plane, or without anything that bright, is left alone.
bloom :: proc(fb: ^framebuffer.Framebuffer, renderer: ^Renderer) {
	if fb.hdr == nil {
		return
	}

	ctx := Bloom_Ctx {
		fb      = fb,
		buffers = &renderer.bloom,
	}

	size := [2]int{fb.width, fb.height}
	if size.x > 2 * MAX_LINE {
		logs.info(.Render, "bloom is left out: %d pixels wide, at most %d", size.x, 2 * MAX_LINE)
		return
	}
	for i in 0 ..< LEVELS {
		size = {(size.x + 1) / 2, (size.y + 1) / 2}
		ctx.sizes[i] = size
		if resize(&ctx.buffers.levels[i], size.x * size.y) != nil {
			logs.warn(.Render, "bloom is left out: no memory at %dx%d", fb.width, fb.height)
			return
		}
	}

	run :: proc(ctx: ^Bloom_Ctx, renderer: ^Renderer, stage: Stage, level, rows: int) {
		ctx.stage, ctx.level = stage, level
		bands := (rows + BAND_ROWS - 1) / BAND_ROWS
		executor.execute(Bloom_Ctx, &renderer.state.executor, bands, ctx, bloom_band)
	}

	run(&ctx, renderer, .Extract, 0, ctx.sizes[0].y)
	lit := false
	for texel in ctx.buffers.levels[0] {
		if simd.reduce_or(transmute(#simd[4]u32)texel) != 0 {
			lit = true
			break
		}
	}
	if !lit {
		return
	}
	for level in 1 ..< LEVELS {
		run(&ctx, renderer, .Down, level, ctx.sizes[level].y)
	}
	for level := LEVELS - 2; level >= 0; level -= 1 {
		run(&ctx, renderer, .Up, level, ctx.sizes[level].y)
	}
	run(&ctx, renderer, .Apply, 0, fb.height)
}

// The part of a pixel's light above the threshold, keeping its colour.
@(private = "file")
excess :: #force_inline proc(r, g, b: f32) -> Rgb {
	// NaN fails too.
	if !(r > THRESHOLD - KNEE || g > THRESHOLD - KNEE || b > THRESHOLD - KNEE) {
		return {}
	}

	color := Rgb{min(r, INPUT_MAX), min(g, INPUT_MAX), min(b, INPUT_MAX), 0}
	brightness := max(min(r, INPUT_MAX), min(g, INPUT_MAX), min(b, INPUT_MAX))
	soft := min(brightness - (THRESHOLD - KNEE), 2 * KNEE)
	over := max(soft * soft / (4 * KNEE), brightness - THRESHOLD)
	return color * (over / brightness)
}

// The mean of the 2x2 texels whose top left one is (x, y), edges repeated.
@(private = "file")
block :: #force_inline proc(texels: []Rgb, size: [2]int, x, y: int) -> Rgb {
	x0, x1 := clamp(x, 0, size.x - 1), clamp(x + 1, 0, size.x - 1)
	y0, y1 := clamp(y, 0, size.y - 1), clamp(y + 1, 0, size.y - 1)
	top := texels[y0 * size.x + x0] + texels[y0 * size.x + x1]
	bottom := texels[y1 * size.x + x0] + texels[y1 * size.x + x1]
	return (top + bottom) * 0.25
}

// Thirteen overlapping blocks of the finer level, weighted toward the middle.
@(private = "file")
downsample :: proc(texels: []Rgb, size: [2]int, x, y: int) -> Rgb {
	cx, cy := x * 2, y * 2
	at :: #force_inline proc(texels: []Rgb, size: [2]int, x, y: int) -> Rgb {
		return block(texels, size, x, y)
	}

	inner :=
		at(texels, size, cx - 1, cy - 1) +
		at(texels, size, cx + 1, cy - 1) +
		at(texels, size, cx - 1, cy + 1) +
		at(texels, size, cx + 1, cy + 1)
	edges :=
		at(texels, size, cx - 2, cy) +
		at(texels, size, cx + 2, cy) +
		at(texels, size, cx, cy - 2) +
		at(texels, size, cx, cy + 2)
	corners :=
		at(texels, size, cx - 2, cy - 2) +
		at(texels, size, cx + 2, cy - 2) +
		at(texels, size, cx - 2, cy + 2) +
		at(texels, size, cx + 2, cy + 2)
	return inner * 0.125 + at(texels, size, cx, cy) * 0.125 + edges * 0.0625 + corners * 0.03125
}

// Upsampling is done an axis at a time. A finer pixel lies a quarter of a coarse
// one from its parent's centre, toward `side`: bilinear between the two, or with
// a 3 tap tent over the finer pixels, three of the coarse ones.
@(private = "file")
Taps :: struct {
	side, parent, other: f32,
}

@(private = "file")
BILINEAR :: Taps{0.25, 0.75, 0}

@(private = "file")
TENT :: Taps{0.3125, 0.625, 0.0625}

// The coarse rows that finer row `y` lies among, blended into `line`.
@(private = "file")
upsample_line :: proc(line: []Rgb, texels: []Rgb, size: [2]int, y: int, taps: Taps) {
	parent := y / 2
	step := 1 if y & 1 == 1 else -1
	side := texels[clamp(parent + step, 0, size.y - 1) * size.x:][:size.x]
	other := texels[clamp(parent - step, 0, size.y - 1) * size.x:][:size.x]
	mid := texels[min(parent, size.y - 1) * size.x:][:size.x]
	for &texel, x in line {
		texel = side[x] * taps.side + mid[x] * taps.parent + other[x] * taps.other
	}
}

@(private = "file")
upsample_at :: #force_inline proc(line: []Rgb, x: int, taps: Taps) -> Rgb {
	last := len(line) - 1
	parent := x / 2
	step := 1 if x & 1 == 1 else -1
	return(
		line[clamp(parent + step, 0, last)] * taps.side +
		line[min(parent, last)] * taps.parent +
		line[clamp(parent - step, 0, last)] * taps.other \
	)
}

@(private = "file")
bloom_band :: proc(ctx: ^Bloom_Ctx, band: int) {
	fb := ctx.fb
	level := ctx.level
	size := ctx.sizes[level]
	rows := fb.height if ctx.stage == .Apply else size.y
	for y in band * BAND_ROWS ..< min((band + 1) * BAND_ROWS, rows) {
		switch ctx.stage {
		case .Extract:
			out := ctx.buffers.levels[0][y * size.x:][:size.x]
			for &texel, x in out {
				sum: Rgb
				for dy in 0 ..< 2 {
					for dx in 0 ..< 2 {
						px := min(x * 2 + dx, fb.width - 1)
						py := min(y * 2 + dy, fb.height - 1)
						i := (py * fb.width + px) * 3
						sum += excess(fb.hdr[i], fb.hdr[i + 1], fb.hdr[i + 2])
					}
				}
				texel = sum * 0.25
			}
		case .Down:
			finer := ctx.buffers.levels[level - 1][:]
			for x in 0 ..< size.x {
				ctx.buffers.levels[level][y * size.x + x] = downsample(
					finer,
					ctx.sizes[level - 1],
					x,
					y,
				)
			}
		case .Up:
			// A 3x3 tent over the coarser level, added to this one.
			buffer: [MAX_LINE / 2]Rgb = ---
			line := buffer[:ctx.sizes[level + 1].x]
			coarse := ctx.buffers.levels[level + 1][:]
			upsample_line(line, coarse, ctx.sizes[level + 1], y, TENT)
			for x in 0 ..< size.x {
				ctx.buffers.levels[level][y * size.x + x] += upsample_at(line, x, TENT)
			}
		case .Apply:
			buffer: [MAX_LINE]Rgb = ---
			line := buffer[:size.x]
			upsample_line(line, ctx.buffers.levels[0][:], size, y, BILINEAR)
			for x in 0 ..< fb.width {
				add := upsample_at(line, x, BILINEAR) * STRENGTH
				i := (y * fb.width + x) * 3
				fb.hdr[i] += simd.extract(add, 0)
				fb.hdr[i + 1] += simd.extract(add, 1)
				fb.hdr[i + 2] += simd.extract(add, 2)
			}
		}
	}
}
