package tiled

// Screen-space ambient occlusion: darkens what nearby surfaces enclose. It reads
// only the depth plane, works on every second pixel of each axis, smooths that,
// and multiplies the HDR plane by the result. Call it after the opaque surfaces
// and before anything composites over them.

import "core:math"
import "src:camera"
import "src:executor"
import "src:framebuffer"
import "src:logs"
import "src:vmath"

@(private = "file")
BAND_ROWS :: 8

// Samples around each point.
@(private = "file")
SAMPLES :: 12

// How much light full enclosure takes away.
@(private = "file")
STRENGTH :: f32(0.6)

// Widest search, in pixels of the half-size image.
@(private = "file")
MAX_PIXEL_RADIUS :: f32(96)

// Half-size planes, reused between frames.
Occlusion_Buffers :: struct {
	depth:     [dynamic]f32, // view depth, 0 = nothing there
	raw, soft: [dynamic]f32, // occlusion, 0 to 1
}

occlusion_destroy :: proc(buffers: ^Occlusion_Buffers) {
	delete(buffers.depth)
	delete(buffers.raw)
	delete(buffers.soft)
	buffers^ = {}
}

@(private = "file")
Stage :: enum {
	Depth,
	Occlude,
	Blur,
	Apply,
}

@(private = "file")
Occlusion_Ctx :: struct {
	fb:            ^framebuffer.Framebuffer,
	buffers:       ^Occlusion_Buffers,
	stage:         Stage,
	width, height: int, // of the half-size planes
	// View depth is offset / (stored depth + scale).
	offset, scale: f32,
	tan_x, tan_y:  f32, // half extents of the view at depth 1
	radius:        f32, // of the search, in world units
	spiral:        [16][SAMPLES][2]f32, // unit offsets for each place in a 4x4 pattern
}

// Darkens the enclosed parts of `fb.hdr`, seen by `cam`, looking `radius` world
// units around each point. A frame without an HDR plane is left alone.
ambient_occlusion :: proc(
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	renderer: ^Renderer,
	radius: f32,
) {
	if fb.hdr == nil || !(radius > 0) {
		return
	}

	buffers := &renderer.occlusion
	width, height := (fb.width + 1) / 2, (fb.height + 1) / 2
	if resize(&buffers.depth, width * height) != nil ||
	   resize(&buffers.raw, width * height) != nil ||
	   resize(&buffers.soft, width * height) != nil {
		logs.warn(
			.Render,
			"ambient occlusion is left out: no memory at %dx%d",
			fb.width,
			fb.height,
		)
		return
	}

	near := cam.near_plane if cam.near_plane > 0 else camera.DEFAULT_NEAR
	far := cam.far_plane if cam.far_plane > 0 else camera.DEFAULT_FAR
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	tan_y := math.tan(fov_y / 2)
	ctx := Occlusion_Ctx {
		fb      = fb,
		buffers = buffers,
		width   = width,
		height  = height,
		offset  = near * far / (far - near),
		scale   = near / (far - near),
		tan_x   = tan_y * f32(fb.width) / f32(fb.height),
		tan_y   = tan_y,
		radius  = radius,
	}

	// A spiral of samples, turned differently at each place of the 4x4 pattern
	// that the blur then averages over.
	GOLDEN_ANGLE :: f32(2.39996323)
	for &points, place in ctx.spiral {
		turn := f32(place * 7 % 16) / 16 * math.TAU
		for &point, i in points {
			distance := math.sqrt((f32(i) + 0.5) / SAMPLES)
			angle := turn + f32(i) * GOLDEN_ANGLE
			point = {math.cos(angle), math.sin(angle)} * distance
		}
	}

	bands := (height + BAND_ROWS - 1) / BAND_ROWS
	for stage in Stage {
		ctx.stage = stage
		executor.execute(Occlusion_Ctx, &renderer.state.executor, bands, &ctx, occlusion_band)
	}
}

// Where the half-size pixel (x, y) is in view space: right, up and ahead.
@(private = "file")
position :: #force_inline proc(ctx: ^Occlusion_Ctx, x, y: int, depth: f32) -> vmath.Vec3 {
	ndc_x := (f32(x * 2) + 0.5) / f32(ctx.fb.width) * 2 - 1
	ndc_y := 1 - (f32(y * 2) + 0.5) / f32(ctx.fb.height) * 2
	return {ndc_x * ctx.tan_x * depth, ndc_y * ctx.tan_y * depth, depth}
}

// The step along the surface to one side or the other of `at`, whichever changes
// depth less, so that a silhouette does not tilt the normal.
@(private = "file")
tangent :: proc(ctx: ^Occlusion_Ctx, x, y, dx, dy: int, at: vmath.Vec3) -> vmath.Vec3 {
	best: vmath.Vec3
	closest := max(f32)
	for side in ([2]int{1, -1}) {
		nx, ny := x + dx * side, y + dy * side
		if nx < 0 || ny < 0 || nx >= ctx.width || ny >= ctx.height {
			continue
		}

		depth := ctx.buffers.depth[ny * ctx.width + nx]
		if depth > 0 && abs(depth - at.z) < closest {
			closest = abs(depth - at.z)
			best = (position(ctx, nx, ny, depth) - at) * f32(side)
		}
	}
	return best
}

@(private = "file")
occlusion_at :: proc(ctx: ^Occlusion_Ctx, x, y: int) -> f32 {
	depth := ctx.buffers.depth[y * ctx.width + x]
	if depth == 0 {
		return 0
	}

	at := position(ctx, x, y, depth)
	normal := vmath.cross(tangent(ctx, x, y, 1, 0, at), tangent(ctx, x, y, 0, 1, at))
	length := vmath.length(normal)
	if length == 0 {
		return 0
	}

	normal /= length
	// Toward the eye.
	if vmath.dot(normal, at) > 0 {
		normal = -normal
	}

	pixels := ctx.radius / (depth * ctx.tan_y) * f32(ctx.height) / 2
	if pixels < 1 {
		return 0
	}

	pixels = min(pixels, MAX_PIXEL_RADIUS)
	sum: f32
	reach := ctx.radius * ctx.radius
	for point in ctx.spiral[(y & 3) * 4 + (x & 3)] {
		sx := x + int(math.round(point.x * pixels))
		sy := y + int(math.round(point.y * pixels))
		if sx < 0 || sy < 0 || sx >= ctx.width || sy >= ctx.height {
			continue
		}

		other := ctx.buffers.depth[sy * ctx.width + sx]
		if other == 0 {
			continue
		}

		toward := position(ctx, sx, sy, other) - at
		squared := vmath.dot(toward, toward)
		if squared >= reach || squared == 0 {
			continue
		}

		// How far above the surface the neighbour rises, less a margin that
		// keeps flat surfaces from shading themselves.
		rise := vmath.dot(normal, toward) / math.sqrt(squared)
		sum += max(rise - 0.1, 0) * (1 - squared / reach)
	}
	return clamp(sum * 4 / SAMPLES, 0, 1)
}

// The 4x4 mean around (x, y) of what lies at much the same depth.
@(private = "file")
blurred_at :: proc(ctx: ^Occlusion_Ctx, x, y: int) -> f32 {
	depth := ctx.buffers.depth[y * ctx.width + x]
	if depth == 0 {
		return 0
	}

	sum, count: f32
	for sy in max(y - 2, 0) ..< min(y + 2, ctx.height) {
		for sx in max(x - 2, 0) ..< min(x + 2, ctx.width) {
			i := sy * ctx.width + sx
			if abs(ctx.buffers.depth[i] - depth) < ctx.radius * 0.5 {
				sum += ctx.buffers.raw[i]
				count += 1
			}
		}
	}
	return sum / count if count > 0 else ctx.buffers.raw[y * ctx.width + x]
}

// Scales the full-size pixels that the half-size row `y` covers, taking each
// one's occlusion from the nearby half-size points at its own depth.
@(private = "file")
apply_row :: proc(ctx: ^Occlusion_Ctx, y: int) {
	fb := ctx.fb
	for fy in y * 2 ..< min(y * 2 + 2, fb.height) {
		for fx in 0 ..< fb.width {
			stored := fb.depth[fy * fb.width + fx]
			if stored == 0 {
				continue
			}

			depth := ctx.offset / (stored + ctx.scale)
			x := fx / 2
			// Pixels on an odd row or column lie halfway to the next point.
			next_x, next_y := min(x + (fx & 1), ctx.width - 1), min(y + (fy & 1), ctx.height - 1)
			sum, weight: f32
			for i in ([4]int{y * ctx.width + x, y * ctx.width + next_x, next_y * ctx.width + x, next_y * ctx.width + next_x}) {
				near := 1 / (0.001 + abs(ctx.buffers.depth[i] - depth) / ctx.radius)
				sum += ctx.buffers.soft[i] * near
				weight += near
			}

			factor := 1 - STRENGTH * sum / weight
			at := (fy * fb.width + fx) * 3
			fb.hdr[at] *= factor
			fb.hdr[at + 1] *= factor
			fb.hdr[at + 2] *= factor
		}
	}
}

@(private = "file")
occlusion_band :: proc(ctx: ^Occlusion_Ctx, band: int) {
	buffers := ctx.buffers
	for y in band * BAND_ROWS ..< min((band + 1) * BAND_ROWS, ctx.height) {
		row := y * ctx.width
		switch ctx.stage {
		case .Depth:
			for x in 0 ..< ctx.width {
				stored := ctx.fb.depth[y * 2 * ctx.fb.width + x * 2]
				buffers.depth[row + x] = ctx.offset / (stored + ctx.scale) if stored > 0 else 0
			}
		case .Occlude:
			for x in 0 ..< ctx.width {
				buffers.raw[row + x] = occlusion_at(ctx, x, y)
			}
		case .Blur:
			for x in 0 ..< ctx.width {
				buffers.soft[row + x] = blurred_at(ctx, x, y)
			}
		case .Apply:
			apply_row(ctx, y)
		}
	}
}
