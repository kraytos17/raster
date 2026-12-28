package tiled

// Reuse of shaded pixels between frames of a moving camera. In every block of 2x2
// quads one quad is shaded; the others take their colours from the last frame, found
// there by their distance from the camera, unless the shaded one no longer looks as
// it did. Which quad is shaded changes from frame to frame.

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:simd"
import "core:slice"
import "src:camera"
import "src:executor"
import "src:framebuffer"
import "src:logs"
import "src:raster"
import "src:vmath"

// The finished pixels of the last opaque pass.
History :: struct {
	planes:      [2][dynamic]simd.f32x4, // colour, then depth
	filled:      [2][dynamic]bool, // by tile, whether the plane may hold anything there
	last:        int, // the plane of the last pass; the other one is written next
	valid:       bool, // `last` can be read
	size:        [2]int,
	view:        View,
	turn:        int, // which quads are shaded next
	unavailable: bool, // no memory; said once
}

// What it takes to go from a pixel and its depth to a point and back.
@(private)
View :: struct {
	position:                  vmath.Vec3,
	right, up, forward:        vmath.Vec3,
	extent:                    [2]f32, // half the picture at distance 1
	depth_scale, depth_offset: f32, // distance = scale / (depth + offset)
}

// How one pass reads the last one and what it leaves for the next.
@(private)
Reuse :: struct {
	old:      []simd.f32x4, // empty: nothing to read
	new:      []simd.f32x4,
	filled:   []bool, // History.filled of `new`
	contrast: f32,
	fresh:    Quad_Set, // of a tile, always shaded
	from, to: View,
	turned:   [3]vmath.Vec3, // axes of `from` along those of `to`
	moved:    vmath.Vec3, // its position there
}

// Part of the distance by which a point may miss the surface of the last frame.
@(private = "file")
DEPTH_TOLERANCE :: 0.005

// The most a slanted surface may add to that.
@(private = "file")
SLANT_TOLERANCE :: 0.1

// Colours in the last frame that differ by more than this many times the contrast
// from one pixel to the next show an edge, which reading between them would blur.
@(private = "file")
EDGE_CONTRASTS :: 5

@(private)
Quad_Colors :: [TILE_QUADS * TILE_QUADS][4]simd.f32x4

// Lets `stop` cut short the drawing from now on, leaving the picture half done; nil
// ends that. It is asked often, on the thread that draws.
interrupt_when :: proc(renderer: ^Renderer, stop: executor.Stop_Fn, data: rawptr) {
	executor.stop_when(&renderer.state.executor, stop, data)
}

// Whether `interrupt_when` cut something short since it was last called.
interrupted :: proc(renderer: ^Renderer) -> bool {
	return renderer.state.executor.stopped
}

// Makes the next pass shade everything, because something other than the camera
// changed.
forget_history :: proc(renderer: ^Renderer) {
	renderer.state.history.valid = false
}

// Whether the next frame of this size has pixels to reuse.
has_history :: proc(renderer: ^Renderer, width, height: int) -> bool {
	history := &renderer.state.history
	return history.valid && history.size == {width, height}
}

@(private)
history_init :: proc(history: ^History, allocator: runtime.Allocator) {
	for &plane in history.planes {
		plane = make([dynamic]simd.f32x4, allocator)
	}
	for &filled in history.filled {
		filled = make([dynamic]bool, allocator)
	}
}

@(private)
history_destroy :: proc(history: ^History) {
	for plane in history.planes {
		delete(plane)
	}
	for filled in history.filled {
		delete(filled)
	}
	history^ = {}
}

// Sets up `reuse` for a pass. Not ok if there is no memory to keep its pixels.
@(private)
history_begin :: proc(
	history: ^History,
	reuse: ^Reuse,
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	contrast: f32,
) -> bool {
	size := [2]int{fb.width, fb.height}
	resized := history.size != size
	tiles :=
		((size.x + RASTER_TILE_SIZE - 1) / RASTER_TILE_SIZE) *
		((size.y + RASTER_TILE_SIZE - 1) / RASTER_TILE_SIZE)
	for &plane, i in history.planes {
		filled := &history.filled[i]
		if resize(&plane, size.x * size.y) != nil || resize(filled, tiles) != nil {
			if !history.unavailable {
				logs.warn(
					.Render,
					"pixels are not reused between frames: no memory for %dx%d",
					size.x,
					size.y,
				)
			}

			history.unavailable = true
			history.valid = false
			history.size = {}
			return false
		}
		if resized {
			slice.fill(filled[:], true)
			history.valid = false
		}
	}

	history.size = size
	history.unavailable = false
	reuse^ = {
		new      = history.planes[1 - history.last][:],
		filled   = history.filled[1 - history.last][:],
		contrast = contrast,
		from     = view_of(cam, size),
	}
	if !history.valid {
		return true
	}

	reuse.old = history.planes[history.last][:]
	reuse.to = history.view
	from, to := &reuse.from, &reuse.to
	for axis, i in ([3]vmath.Vec3{from.right, from.up, from.forward}) {
		reuse.turned[i] = along(to, axis)
	}

	reuse.moved = along(to, from.position - to.position)
	// Neighbouring blocks take turns in a different order, so that no regular
	// pattern shows.
	ORDER := [4]int{0, 3, 1, 2}
	for index in 0 ..< TILE_QUADS * TILE_QUADS {
		column, row := index % TILE_QUADS, index / TILE_QUADS
		turn := history.turn + column / 2 + row / 2 * 2
		if ORDER[turn % 4] == column % 2 + row % 2 * 2 {
			reuse.fresh += {index}
		}
	}
	return true
}

// Makes what the pass left the last frame.
@(private)
history_end :: proc(history: ^History, reuse: ^Reuse) {
	history.last = 1 - history.last
	history.view = reuse.from
	history.valid = true
	history.turn = (history.turn + 1) % 4
}

@(private = "file")
view_of :: proc(cam: camera.Camera, size: [2]int) -> View {
	forward, up := camera.direction(cam)
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	near := cam.near_plane if cam.near_plane > 0 else camera.DEFAULT_NEAR
	far := cam.far_plane if cam.far_plane > 0 else camera.DEFAULT_FAR
	half := math.tan(fov_y * 0.5)
	return {
		position = cam.position,
		right = vmath.cross(forward, up),
		up = up,
		forward = forward,
		extent = {half * f32(size.x) / f32(size.y), half},
		depth_scale = near * far / (far - near),
		depth_offset = near / (far - near),
	}
}

@(private = "file")
along :: proc(view: ^View, v: vmath.Vec3) -> vmath.Vec3 {
	return {vmath.dot(v, view.right), vmath.dot(v, view.up), vmath.dot(v, view.forward)}
}

// The colours the pixels of `quads` had in the last frame, for those quads whose
// surface was in sight there, and `smooth`, those of them without an edge. All their
// pixels must show a surface.
@(private)
look_up :: proc(
	reuse: ^Reuse,
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	quads: Quad_Set,
	colors: ^Quad_Colors,
) -> (
	found, smooth: Quad_Set,
) {
	Lanes :: simd.f32x4
	// The fourth lane is the depth, which does not count.
	edge := Lanes(EDGE_CONTRASTS * reuse.contrast)
	width, height := f32(fb.width), f32(fb.height)
	from, to := &reuse.from, &reuse.to
	step := [2]f32{from.extent.x * 2 / width, from.extent.y * 2 / height}
	center := [2]Lanes{width * 0.5 - 0.5, height * 0.5 - 0.5}
	scale := [2]Lanes{width * 0.5 / to.extent.x, height * 0.5 / to.extent.y}
	turned, moved := reuse.turned, reuse.moved
	search: for index in quads {
		x := region.min_x + index % TILE_QUADS * 2
		y := region.min_y + index / TILE_QUADS * 2
		row := y * fb.width + x
		below := row + fb.width
		depth := Lanes{fb.depth[row], fb.depth[row + 1], fb.depth[below], fb.depth[below + 1]}
		distance := Lanes(from.depth_scale) / (depth + Lanes(from.depth_offset))

		across := Lanes(f32(x) + 0.5) + Lanes{0, 1, 0, 1}
		down := Lanes(f32(y) + 0.5) + Lanes{0, 0, 1, 1}
		across = across * Lanes(step.x) - Lanes(from.extent.x)
		down = Lanes(from.extent.y) - down * Lanes(step.y)
		point: [3]Lanes = ---
		#unroll for i in 0 ..< 3 {
			ray := across * Lanes(turned[0][i]) + down * Lanes(turned[1][i]) + Lanes(turned[2][i])
			point[i] = ray * distance + Lanes(moved[i])
		}

		away := point[2]
		old_x := point[0] / away * scale.x + center.x
		old_y := center.y - point[1] / away * scale.y
		inside :=
			simd.lanes_gt(away, Lanes(0)) &
			simd.lanes_ge(old_x, Lanes(0)) &
			simd.lanes_ge(old_y, Lanes(0)) &
			simd.lanes_lt(old_x, Lanes(width - 1)) &
			simd.lanes_lt(old_y, Lanes(height - 1))
		if simd.reduce_and(inside) == 0 {
			continue
		}

		slant := simd.reduce_max(simd.abs(distance - Lanes(simd.extract(distance, 0))))
		tolerance :=
			away * Lanes(DEPTH_TOLERANCE) + simd.min(Lanes(slant), away * Lanes(SLANT_TOLERANCE))

		lowest := Lanes(to.depth_scale) / (away + tolerance) - Lanes(to.depth_offset)
		highest := Lanes(to.depth_scale) / (away - tolerance) - Lanes(to.depth_offset)
		columns := simd.to_array(old_x)
		rows := simd.to_array(old_y)
		lowest_depths, highest_depths := simd.to_array(lowest), simd.to_array(highest)
		excess := Lanes(0)
		for lane in 0 ..< 4 {
			column, line := int(columns[lane]), int(rows[lane])
			at := line * fb.width + column
			a, b := reuse.old[at], reuse.old[at + 1]
			c, d := reuse.old[at + fb.width], reuse.old[at + fb.width + 1]
			high := simd.max(simd.max(a, b), simd.max(c, d))
			low := simd.min(simd.min(a, b), simd.min(c, d))
			nearest, farthest := simd.extract(high, 3), simd.extract(low, 3)
			// Where nothing was drawn the depth is 0.
			if !(farthest > 0 &&
				   farthest >= lowest_depths[lane] &&
				   nearest <= highest_depths[lane]) {
				continue search
			}

			excess = simd.max(excess, high - low - (high + Lanes(DARK)) * edge)
			right := Lanes(columns[lane] - f32(column))
			lower := Lanes(rows[lane] - f32(line))
			top := a + (b - a) * right
			bottom := c + (d - c) * right
			colors[index][lane] = top + (bottom - top) * lower
		}

		found += {index}
		if simd.reduce_max(simd.replace(excess, 3, 0)) <= 0 {
			smooth += {index}
		}
	}
	return found, smooth
}

// Those of `quads` that look now as they did, going by their shaded pixels.
@(private)
unchanged :: proc(
	reuse: ^Reuse,
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	quads: Quad_Set,
	colors: ^Quad_Colors,
) -> (
	same: Quad_Set,
) {
	search: for index in quads {
		for color, lane in colors[index] {
			old := simd.to_array(color)
			now := quad_pixel(fb, region, index, lane)^
			if !close(now, {old[0], old[1], old[2]}, reuse.contrast) {
				continue search
			}
		}
		same += {index}
	}
	return same
}

// All quads of the blocks that `quads` lie in.
@(private)
blocks_of :: proc(quads: Quad_Set) -> (all: Quad_Set) {
	for index in quads {
		first := index &~ (TILE_QUADS | 1)
		all += {first, first + 1, first + TILE_QUADS, first + TILE_QUADS + 1}
	}
	return all
}

@(private)
store_quads :: proc(
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	quads: Quad_Set,
	colors: ^Quad_Colors,
) {
	for index in quads {
		for color, lane in colors[index] {
			old := simd.to_array(color)
			quad_pixel(fb, region, index, lane)^ = {old[0], old[1], old[2]}
		}
	}
}

// Leaves a finished tile for the next frame. An `empty` one shows no surface.
@(private)
keep_tile :: proc(
	reuse: ^Reuse,
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	tile: int,
	empty: bool,
) {
	if empty && !reuse.filled[tile] {
		return
	}

	reuse.filled[tile] = !empty
	for y in region.min_y ..< region.max_y {
		row := y * fb.width
		kept := reuse.new[row + region.min_x:row + region.max_x]
		if empty {
			slice.fill(kept, simd.f32x4(0))
			continue
		}

		depths := fb.depth[row + region.min_x:][:len(kept)]
		colors := fb.hdr[(row + region.min_x) * 3:][:len(kept) * 3]
		// Four values at once, the last of which belongs to the next pixel.
		last := len(kept) - 1
		for i in 0 ..< last {
			four := intrinsics.unaligned_load((^simd.f32x4)(&colors[i * 3]))
			kept[i] = simd.replace(four, 3, depths[i])
		}
		kept[last] = {colors[last * 3], colors[last * 3 + 1], colors[last * 3 + 2], depths[last]}
	}
}

@(private = "file")
quad_pixel :: #force_inline proc(
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	index, lane: int,
) -> ^vmath.Vec3 {
	x := region.min_x + index % TILE_QUADS * 2 + lane & 1
	y := region.min_y + index / TILE_QUADS * 2 + lane >> 1
	return (^vmath.Vec3)(raw_data(fb.hdr[(y * fb.width + x) * 3:][:3]))
}
