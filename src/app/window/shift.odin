package window

// Showing a finished picture from where the camera is now. The picture is cut into small
// cells whose corners know how far away what they show is, so each can be moved to where
// it would be seen. What was hidden before cannot appear: cells stretch over it.

import "core:c"
import "core:math"
import cameras "src:camera"
import "src:executor"
import "src:tiled"
import "src:vmath"
import "vendor:sdl3"

// Pixels of the picture to a cell, unless that makes more than MAX_COLUMNS.
@(private = "file")
CELL :: 8

@(private = "file")
MAX_COLUMNS :: 168

// The part of the picture that may be stretched over when the camera moves away from where
// it was drawn. Past that it waits there for the next one.
@(private = "file")
MAX_OPEN :: 0.02

// How much less it counts what its borders leave open. The picture that only turned
// shows there, which is close to what belongs there.
@(private = "file")
BORDER_WEIGHT :: 0.1

// Distances that cells are ordered by.
@(private = "file")
SHELLS :: 256

// A cell that gets so many times wider or higher is stretched over a gap.
@(private = "file")
TORN :: 3

// The picture is not shown from more than about 60 degrees aside.
@(private = "file")
LEAST_FACING :: 0.5

@(private)
Relief :: struct {
	camera:        cameras.Camera, // the picture was drawn from
	columns, rows: int, // of corners
	distances:     [dynamic]f32, // ahead of the camera, by corner
	order:         [dynamic]i32, // the first corner of each cell, farthest cell first
}

@(private)
relief_destroy :: proc(relief: ^Relief) {
	delete(relief.distances)
	delete(relief.order)
	relief^ = {}
}

@(private = "file")
Basis :: struct {
	position, right, up, forward: vmath.Vec3,
	extent:                       [2]f32, // half the picture at distance 1
}

@(private = "file")
basis_of :: proc(camera: cameras.Camera, aspect: f32) -> Basis {
	forward, up := cameras.direction(camera)
	half := math.tan((camera.fov_y if camera.fov_y > 0 else cameras.DEFAULT_FOV_Y) / 2)
	return {camera.position, vmath.cross(forward, up), up, forward, {half * aspect, half}}
}

// Through a place of the picture, (0, 0) at its top left and (1, 1) at its bottom right,
// one unit ahead.
@(private = "file")
ray_at :: proc(basis: ^Basis, at: [2]f32) -> vmath.Vec3 {
	return(
		basis.forward +
		basis.right * ((2 * at.x - 1) * basis.extent.x) +
		basis.up * ((1 - 2 * at.y) * basis.extent.y) \
	)
}

@(private = "file")
corner_at :: proc(relief: ^Relief, column, row: int) -> [2]f32 {
	return {f32(column) / f32(relief.columns - 1), f32(row) / f32(relief.rows - 1)}
}

@(private = "file")
Relief_Rows :: struct {
	relief:        ^Relief,
	depth:         []f32,
	width, height: int,
	cell:          f32,
	scale, offset: f32, // distance = scale / (depth + offset)
	basis:         Basis,
	floor:         Maybe(f32),
}

// The distances of one row of corners.
@(private = "file")
read_row :: proc(ctx: ^Relief_Rows, row: int) {
	relief, cell := ctx.relief, ctx.cell
	width, height := ctx.width, ctx.height
	ground, has_floor := ctx.floor.?
	for column in 0 ..< relief.columns {
		at := corner_at(relief, column, row)
		// The nearest thing in the cells around it, so that the cells at the edge of
		// something move with it whole and do not tear its outline.
		stored: f32
		for down in -2 ..= 2 {
			y := clamp(int(at.y * f32(height) + f32(down) * cell / 2), 0, height - 1)
			line := ctx.depth[y * width:][:width]
			for across in -2 ..= 2 {
				x := clamp(int(at.x * f32(width) + f32(across) * cell / 2), 0, width - 1)
				stored = max(stored, line[x])
			}
		}

		distance := ctx.scale / (stored + ctx.offset)
		if stored == 0 && has_floor {
			down := ray_at(&ctx.basis, at).y
			if reach := (ground - ctx.basis.position.y) / down; reach > 0 && reach < distance {
				distance = reach
			}
		}
		relief.distances[row * relief.columns + column] = distance
	}
}

// Reads the relief of a picture drawn by `camera` from its depth, on the threads of
// `tiles`. Where nothing solid was drawn, a floor at the height `floor` counts.
@(private)
relief_read :: proc(
	relief: ^Relief,
	tiles: ^tiled.Renderer,
	depth: []f32,
	width, height: int,
	picture_width: int,
	camera: cameras.Camera,
	floor: Maybe(f32),
) {
	cell := max(f32(CELL), f32(picture_width) / MAX_COLUMNS) * f32(width) / f32(picture_width)
	relief.camera = camera
	relief.camera.jitter = {}
	relief.columns = max(int(f32(width) / cell), 1) + 1
	relief.rows = max(int(f32(height) / cell), 1) + 1
	count := relief.columns * relief.rows
	if resize(&relief.distances, count) != nil ||
	   resize(&relief.order, (relief.columns - 1) * (relief.rows - 1)) != nil {
		relief.columns, relief.rows = 0, 0
		return
	}

	near := camera.near_plane if camera.near_plane > 0 else cameras.DEFAULT_NEAR
	far := camera.far_plane if camera.far_plane > 0 else cameras.DEFAULT_FAR
	scale, offset := near * far / (far - near), near / (far - near)
	ctx := Relief_Rows {
		relief = relief,
		depth  = depth,
		width  = width,
		height = height,
		cell   = cell,
		scale  = scale,
		offset = offset,
		basis  = basis_of(camera, f32(width) / f32(height)),
		floor  = floor,
	}
	executor.execute(Relief_Rows, &tiles.state.executor, relief.rows, &ctx, read_row)

	// Shells of equal depth as it is stored, which are thinner the nearer they are.
	shell_of :: proc(relief: ^Relief, first: int, scale, offset: f32) -> int {
		d, below := relief.distances[:], first + relief.columns
		farthest := max(d[first], d[first + 1], d[below], d[below + 1])
		return clamp(int(math.sqrt(max(scale / farthest - offset, 0)) * SHELLS), 0, SHELLS - 1)
	}
	starts: [SHELLS + 1]int
	for pass in 0 ..< 2 {
		for row in 0 ..< relief.rows - 1 {
			for column in 0 ..< relief.columns - 1 {
				first := row * relief.columns + column
				shell := shell_of(relief, first, scale, offset)
				if pass == 0 {
					starts[shell + 1] += 1
				} else {
					relief.order[starts[shell]] = i32(first)
					starts[shell] += 1
				}
			}
		}
		if pass == 0 {
			for i in 1 ..= SHELLS {
				starts[i] += starts[i - 1]
			}
		}
	}
}

// Where each corner is seen from `to`, as parts of the picture's width and height. Those
// behind the camera are not a number. Without `distances` only the turn counts.
@(private = "file")
place :: proc(relief: ^Relief, from, to: ^Basis, distances: []f32, places: [][2]f32) {
	moved := from.position - to.position
	for row in 0 ..< relief.rows {
		for column in 0 ..< relief.columns {
			at := row * relief.columns + column
			point := ray_at(from, corner_at(relief, column, row))
			nearest := f32(0.05)
			if distances != nil {
				nearest *= distances[at]
				point = point * distances[at] + moved
			}

			ahead := vmath.dot(point, to.forward)
			if ahead <= nearest {
				places[at] = math.nan_f32()
				continue
			}
			places[at] = {
				0.5 + vmath.dot(point, to.right) / (ahead * to.extent.x) * 0.5,
				0.5 - vmath.dot(point, to.up) / (ahead * to.extent.y) * 0.5,
			}
		}
	}
}

// About how much of the view has nothing to show: what cells are stretched over, and what
// the borders leave open, compared to a camera that only `turned`.
@(private = "file")
open_part :: proc(relief: ^Relief, places, turned: [][2]f32) -> (open: f32) {
	clip :: proc(p: [2]f32) -> [2]f32 {
		return {clamp(p.x, 0, 1), clamp(p.y, 0, 1)}
	}

	wide := TORN * [2]f32{1 / f32(relief.columns - 1), 1 / f32(relief.rows - 1)}
	for first in relief.order {
		below := int(first) + relief.columns
		a, b := places[first], places[first + 1]
		c, d := places[below], places[below + 1]
		// Cells with a corner behind the camera are left out.
		sum := a.x + b.x + c.x + d.x
		if sum != sum {
			continue
		}

		low := [2]f32{min(a.x, b.x, c.x, d.x), min(a.y, b.y, c.y, d.y)}
		high := [2]f32{max(a.x, b.x, c.x, d.x), max(a.y, b.y, c.y, d.y)}
		if high.x - low.x > wide.x || high.y - low.y > wide.y {
			// Half a box, as most torn cells are slanted.
			size := clip(high) - clip(low)
			open += size.x * size.y / 2
		}
	}

	inward :: proc(now, before, sign: f32) -> f32 {
		if now != now || before != before {
			return 0
		}
		return BORDER_WEIGHT * max(sign * (now - before), 0)
	}

	last := relief.columns - 1
	for row in 0 ..< relief.rows {
		left, right := row * relief.columns, row * relief.columns + last
		open += inward(places[left].x, turned[left].x, 1) / f32(relief.rows)
		open += inward(places[right].x, turned[right].x, -1) / f32(relief.rows)
	}

	bottom := (relief.rows - 1) * relief.columns
	for column in 0 ..< relief.columns {
		open += inward(places[column].y, turned[column].y, 1) / f32(relief.columns)
		low := bottom + column
		open += inward(places[low].y, turned[low].y, -1) / f32(relief.columns)
	}
	return open
}

// The part of the view, from its low to its high corner, that the moved picture covers for
// certain. Empty if some of its cells are left out.
@(private)
covered_part :: proc(relief: ^Relief, places: [][2]f32) -> (low, high: [2]f32) {
	low, high = {0, 0}, {1, 1}
	for place in places {
		if place.x != place.x {
			return 0, 0
		}
	}

	last, bottom := relief.columns - 1, (relief.rows - 1) * relief.columns
	for row in 0 ..< relief.rows {
		low.x = max(low.x, places[row * relief.columns].x)
		high.x = min(high.x, places[row * relief.columns + last].x)
	}
	for column in 0 ..< relief.columns {
		low.y = max(low.y, places[column].y)
		high.y = min(high.y, places[bottom + column].y)
	}
	return low, high
}

@(private)
same_view :: proc(a, b: cameras.Camera) -> bool {
	return a.position == b.position && a.yaw == b.yaw && a.pitch == b.pitch && a.fov_y == b.fov_y
}

@(private)
Shifted :: struct {
	turned: [][2]f32, // the corners as if only the camera's direction had changed
	moved:  [][2]f32, // and with its position; nil if that is the same
}

// Where the corners of a picture are seen from `camera`, in the temporary allocator. Not ok
// if that is too far from where it was drawn.
@(private)
shift :: proc(
	relief: ^Relief,
	camera: cameras.Camera,
	aspect: f32,
) -> (
	result: Shifted,
	ok: bool,
) {
	if relief.columns == 0 {
		return {}, false
	}

	from, to := basis_of(relief.camera, aspect), basis_of(camera, aspect)
	if vmath.dot(from.forward, to.forward) < LEAST_FACING {
		return {}, false
	}

	count := relief.columns * relief.rows
	result.turned = make([][2]f32, count, context.temp_allocator)
	place(relief, &from, &to, nil, result.turned)
	if from.position == to.position {
		return result, true
	}

	result.moved = make([][2]f32, count, context.temp_allocator)
	goal := to.position
	place(relief, &from, &to, relief.distances[:], result.moved)
	if open_part(relief, result.moved, result.turned) <= MAX_OPEN {
		return result, true
	}

	// As far along as it may go.
	low, high := f32(0), f32(1)
	for _ in 0 ..< 6 {
		share := (low + high) / 2
		to.position = from.position + (goal - from.position) * share
		place(relief, &from, &to, relief.distances[:], result.moved)
		if open_part(relief, result.moved, result.turned) <= MAX_OPEN {
			low = share
		} else {
			high = share
		}
	}

	to.position = from.position + (goal - from.position) * low
	place(relief, &from, &to, relief.distances[:], result.moved)
	return result, true
}

// Draws `texture`, the picture of `relief`, over the whole output of `size` pixels as seen
// from `camera`.
@(private)
draw_shifted :: proc(
	renderer: ^sdl3.Renderer,
	texture: ^sdl3.Texture,
	relief: ^Relief,
	camera: cameras.Camera,
	size: [2]f32,
	alpha: f32,
) {
	shifted: Shifted
	ok := false
	if !same_view(relief.camera, camera) {
		shifted, ok = shift(relief, camera, size.x / size.y)
	}
	if !ok {
		sdl3.SetTextureAlphaMod(texture, u8(255 * alpha))
		sdl3.RenderTexture(renderer, texture, nil, nil)
		return
	}

	count := 2 * len(relief.distances) + 16
	vertices := make([dynamic]sdl3.Vertex, 0, count, context.temp_allocator)
	indices := make([dynamic]c.int, 0, 6 * count, context.temp_allocator)
	color := sdl3.FColor{1, 1, 1, alpha}
	add :: proc(vertices: ^[dynamic]sdl3.Vertex, at, uv, size: [2]f32, color: sdl3.FColor) {
		append(vertices, sdl3.Vertex{sdl3.FPoint(at * size), color, sdl3.FPoint(uv)})
	}

	// Under everything the picture turned alone, whose borders run on outward, so that
	// nothing stays empty.
	add_corners :: proc(
		vertices: ^[dynamic]sdl3.Vertex,
		indices: ^[dynamic]c.int,
		relief: ^Relief,
		places: [][2]f32,
		low, high: [2]f32, // cells within are left out
		size: [2]f32,
		color: sdl3.FColor,
	) {
		base := c.int(len(vertices))
		for place, i in places {
			uv := corner_at(relief, i % relief.columns, i / relief.columns)
			add(vertices, place, uv, size, color)
		}
		for first in relief.order {
			below := int(first) + relief.columns
			corners := [4][2]f32 {
				places[first],
				places[first + 1],
				places[below],
				places[below + 1],
			}
			sum := corners[0].x + corners[1].x + corners[2].x + corners[3].x
			if sum != sum {
				continue
			}

			hidden := true
			for p in corners {
				hidden &&= p.x >= low.x && p.y >= low.y && p.x <= high.x && p.y <= high.y
			}
			if hidden {
				continue
			}
			a, b := base + c.int(first), base + c.int(below)
			append(indices, a, a + 1, b, a + 1, b + 1, b)
		}
	}

	last_column, last_row := relief.columns - 1, relief.rows - 1
	corners := [5][2]int{{0, 0}, {last_column, 0}, {last_column, last_row}, {0, last_row}, {0, 0}}
	for side in 0 ..< 4 {
		from, to := corners[side], corners[side + 1]
		a := shifted.turned[from.y * relief.columns + from.x]
		b := shifted.turned[to.y * relief.columns + to.x]
		if a.x != a.x || b.x != b.x {
			continue
		}

		out := [4][2]f32{{0, -1}, {1, 0}, {0, 1}, {-1, 0}}
		first := c.int(len(vertices))
		uv_a, uv_b := corner_at(relief, from.x, from.y), corner_at(relief, to.x, to.y)
		add(&vertices, a, uv_a, size, color)
		add(&vertices, b, uv_b, size, color)
		add(&vertices, a + out[side] - out[(side + 1) % 4], uv_a, size, color)
		add(&vertices, b + out[side] + out[(side + 1) % 4], uv_b, size, color)
		append(&indices, first, first + 1, first + 2, first + 1, first + 3, first + 2)
	}

	low, high: [2]f32
	if shifted.moved != nil {
		low, high = covered_part(relief, shifted.moved)
	}
	add_corners(&vertices, &indices, relief, shifted.turned, low, high, size, color)
	if shifted.moved != nil {
		add_corners(&vertices, &indices, relief, shifted.moved, 0, 0, size, color)
	}
	sdl3.RenderGeometry(
		renderer,
		texture,
		raw_data(vertices),
		c.int(len(vertices)),
		raw_data(indices),
		c.int(len(indices)),
	)
}
