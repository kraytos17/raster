package openness

// How much of its surroundings each place around a model sees past the model itself.
// A grid of cells holds, for each, the share of directions that lead out into the open
// and where they lie on the whole, which is enough to dim what is reflected from
// behind a wall.

import "core:math"
import "core:simd"
import "core:sync"
import "core:thread"
import "core:time"
import "src:logs"
import meshes "src:mesh"
import "src:vmath"

@(private = "file")
F32x8 :: #simd[8]f32

// Cells along the longest side of the model.
@(private = "file")
CELLS :: 96

// Cells added to every side of the model, half of them at either end.
@(private = "file")
MARGIN :: 4

// Lines along which cells look out, both ways.
@(private = "file")
AXES :: 32

// Each axis has a square map of the model as seen along it.
@(private = "file")
MAP_SIZE :: 512

// Map texels a cell may lie behind the surface it touches.
@(private = "file")
BIAS :: 3

@(private = "file")
MAX_THREADS :: 8

Volume :: struct {
	// The share of open directions, then three times their mean, so that the share seen
	// toward a unit vector is about the first plus its dot product with the others.
	cells:  [][4]f32,
	size:   [3]int,
	origin: vmath.Vec3, // the middle of the first cell
	cell:   f32, // width of a cell
}

destroy :: proc(volume: ^Volume) {
	delete(volume.cells)
	volume^ = {}
}

@(private = "file")
Job :: struct {
	casters: []^meshes.Mesh,
	center:  vmath.Vec3,
	radius:  f32, // of the sphere every map covers
	axes:    [AXES]matrix[3, 3]f32, // across, up and along each axis, by row
	maps:    [][2]f32, // the nearest and the farthest surface, map after map
	volume:  ^Volume,
	next:    int, // atomic
}

@(private = "file")
Worker :: struct {
	job:     ^Job,
	run:     proc(worker: ^Worker),
	corners: []vmath.Vec3, // room for the vertices of any caster
}

// The volume around `casters`, made on several threads. Empty if they have no extent
// or there is no memory for it.
build :: proc(casters: []^meshes.Mesh) -> (volume: Volume) {
	start := time.tick_now()
	low, high := vmath.Vec3(max(f32)), vmath.Vec3(min(f32))
	most := 0
	for mesh in casters {
		most = max(most, len(mesh.positions))
		for p in mesh.positions {
			for axis in 0 ..< 3 {
				low[axis], high[axis] = min(low[axis], p[axis]), max(high[axis], p[axis])
			}
		}
	}

	sides := high - low
	longest := max(sides.x, sides.y, sides.z)
	if !(longest > 0) || math.is_inf(longest) {
		return {}
	}

	volume.cell = longest / CELLS
	for axis in 0 ..< 3 {
		volume.size[axis] = int(math.ceil(sides[axis] / volume.cell)) + MARGIN
		volume.origin[axis] =
			(low[axis] + high[axis]) * 0.5 - f32(volume.size[axis] - 1) * 0.5 * volume.cell
	}

	job := Job {
		casters = casters,
		center  = (low + high) * 0.5,
		radius  = vmath.length(sides) * 0.5 + 2 * volume.cell,
		volume  = &volume,
	}
	for &axis, i in job.axes {
		axis = axis_frame(i)
	}

	count := volume.size.x * volume.size.y * volume.size.z
	corners, corners_err := make([]vmath.Vec3, MAX_THREADS * most)
	defer delete(corners)
	maps, maps_err := make([][2]f32, AXES * MAP_SIZE * MAP_SIZE)
	defer delete(maps)
	before, before_err := make([][4]f32, count)
	defer delete(before)
	cells, cells_err := make([][4]f32, count)
	if corners_err != nil || maps_err != nil || before_err != nil || cells_err != nil {
		delete(cells)
		logs.info(.Load, "reflections are not blocked by the model: no memory")
		return {}
	}

	job.maps, volume.cells = maps, cells
	workers: [MAX_THREADS]Worker
	for &worker, i in workers {
		worker = {
			job     = &job,
			corners = corners[i * most:][:most],
		}
	}

	run_all(&workers, draw_maps)
	run_all(&workers, look_out)
	for _ in 0 ..< 2 {
		copy(before, cells)
		fill_solid(&volume, before)
	}

	logs.debug(
		.Load,
		"openness around %d meshes: %dx%dx%d cells of %.4f, in %.1f ms",
		len(casters),
		volume.size.x,
		volume.size.y,
		volume.size.z,
		volume.cell,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return volume
}

// The axes spread evenly over the upper half of the sphere; the lower half holds their
// other ends.
@(private = "file")
axis_frame :: proc(index: int) -> matrix[3, 3]f32 {
	GOLDEN_ANGLE :: f32(2.39996323)
	y := 1 - (f32(index) + 0.5) / AXES
	ring := math.sqrt(1 - y * y)
	angle := f32(index) * GOLDEN_ANGLE
	along := vmath.Vec3{ring * math.cos(angle), y, ring * math.sin(angle)}
	helper: vmath.Vec3 = {0, 1, 0} if y < 0.9 else {1, 0, 0}
	across := vmath.normalize(vmath.cross(helper, along))
	up := vmath.cross(along, across)
	return {across.x, across.y, across.z, up.x, up.y, up.z, along.x, along.y, along.z}
}

// Runs `run` on every worker, the first of them here.
@(private = "file")
run_all :: proc(workers: ^[MAX_THREADS]Worker, run: proc(worker: ^Worker)) {
	workers[0].job.next = 0
	threads: [MAX_THREADS - 1]^thread.Thread
	for &worker in workers {
		worker.run = run
	}
	for &started, i in threads {
		// A thread that fails to start leaves its share to the others.
		started = thread.create_and_start_with_data(&workers[i + 1], run_thread, context)
		if started == nil {
			logs.debug(.Load, "openness thread %d did not start, the others do its share", i)
		}
	}

	run(&workers[0])
	for started in threads {
		if started != nil {
			thread.join(started)
			thread.destroy(started)
		}
	}
}

@(private = "file")
run_thread :: proc(data: rawptr) {
	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread("openness")
	worker := (^Worker)(data)
	worker.run(worker)
}

@(private = "file")
draw_maps :: proc(worker: ^Worker) {
	job := worker.job
	for {
		index := sync.atomic_add(&job.next, 1)
		if index >= AXES {
			return
		}

		target := job.maps[index * MAP_SIZE * MAP_SIZE:][:MAP_SIZE * MAP_SIZE]
		for &texel in target {
			texel = {max(f32), min(f32)}
		}

		scale := MAP_SIZE / (2 * job.radius)
		for mesh in job.casters {
			for p, i in mesh.positions {
				seen := job.axes[index] * (p - job.center)
				worker.corners[i] = {
					(seen.x + job.radius) * scale,
					(seen.y + job.radius) * scale,
					seen.z,
				}
			}
			for i := 0; i + 2 < len(mesh.indices); i += 3 {
				draw_triangle(
					target,
					worker.corners[mesh.indices[i]],
					worker.corners[mesh.indices[i + 1]],
					worker.corners[mesh.indices[i + 2]],
				)
			}
		}
	}
}

// Widens the depths of every texel whose middle the triangle covers.
@(private = "file")
draw_triangle :: proc(target: [][2]f32, a, b, c: vmath.Vec3) {
	first_x := max(int(math.ceil(min(a.x, b.x, c.x) - 0.5)), 0)
	last_x := min(int(math.floor(max(a.x, b.x, c.x) - 0.5)), MAP_SIZE - 1)
	first_y := max(int(math.ceil(min(a.y, b.y, c.y) - 0.5)), 0)
	last_y := min(int(math.floor(max(a.y, b.y, c.y) - 0.5)), MAP_SIZE - 1)
	if first_x > last_x || first_y > last_y {
		return
	}

	ab, ac := b - a, c - a
	area := ab.x * ac.y - ac.x * ab.y
	if !(abs(area) > 1e-9) {
		return
	}

	inverse := 1 / area
	for row in first_y ..= last_y {
		y := f32(row) + 0.5 - a.y
		for column in first_x ..= last_x {
			x := f32(column) + 0.5 - a.x
			weight_b := (x * ac.y - ac.x * y) * inverse
			weight_c := (ab.x * y - x * ab.y) * inverse
			if weight_b >= 0 && weight_c >= 0 && weight_b + weight_c <= 1 {
				depth := a.z + ab.z * weight_b + ac.z * weight_c
				texel := &target[row * MAP_SIZE + column]
				texel[0], texel[1] = min(texel[0], depth), max(texel[1], depth)
			}
		}
	}
}

// Finds the open directions of every cell, a layer at a time.
@(private = "file")
look_out :: proc(worker: ^Worker) {
	job := worker.job
	volume := job.volume
	scale := MAP_SIZE / (2 * job.radius)
	bias := BIAS * job.radius / MAP_SIZE
	for {
		z := sync.atomic_add(&job.next, 1)
		if z >= volume.size.z {
			return
		}

		at := z * volume.size.y * volume.size.x
		for y in 0 ..< volume.size.y {
			for x in 0 ..< volume.size.x {
				cell := volume.origin + vmath.Vec3{f32(x), f32(y), f32(z)} * volume.cell
				from := cell - job.center
				open: f32
				toward: vmath.Vec3
				for axis, i in job.axes {
					seen := axis * from
					column := clamp(int((seen.x + job.radius) * scale), 0, MAP_SIZE - 1)
					row := clamp(int((seen.y + job.radius) * scale), 0, MAP_SIZE - 1)
					depths := job.maps[(i * MAP_SIZE + row) * MAP_SIZE + column]
					along := vmath.Vec3{axis[2, 0], axis[2, 1], axis[2, 2]}
					if seen.z >= depths[1] - bias {
						open += 1
						toward += along
					}
					if seen.z <= depths[0] + bias {
						open += 1
						toward -= along
					}
				}

				toward *= 3
				volume.cells[at] = [4]f32{open, toward.x, toward.y, toward.z} / (2 * AXES)
				at += 1
			}
		}
	}
}

// Gives cells that see nothing the mean of their neighbours that do. A surface beside
// solid ground would be dimmed by it otherwise. `before` is a copy of the cells.
@(private = "file")
fill_solid :: proc(volume: ^Volume, before: [][4]f32) {
	size := volume.size
	at := 0
	for z in 0 ..< size.z {
		for y in 0 ..< size.y {
			for x in 0 ..< size.x {
				defer at += 1
				if before[at][0] > 0 {
					continue
				}

				sum: [4]f32
				count: f32
				for near_z in max(z - 1, 0) ..= min(z + 1, size.z - 1) {
					for near_y in max(y - 1, 0) ..= min(y + 1, size.y - 1) {
						for near_x in max(x - 1, 0) ..= min(x + 1, size.x - 1) {
							near := before[(near_z * size.y + near_y) * size.x + near_x]
							if near[0] > 0 {
								sum += near
								count += 1
							}
						}
					}
				}
				if count > 0 {
					volume.cells[at] = sum / count
				}
			}
		}
	}
}

// The cells around each position, blended. A position beyond the grid takes its
// nearest cells, and one that is not a number any.
sample8 :: proc(volume: ^Volume, position: [3]F32x8) -> (open: [4]F32x8) {
	Cell :: simd.f32x4
	first: [3][8]i32
	part: [3][8]f32
	for axis in 0 ..< 3 {
		at := (position[axis] - F32x8(volume.origin[axis])) * F32x8(1 / volume.cell)
		at = simd.select(
			simd.lanes_ge(at, F32x8(0)),
			simd.min(at, F32x8(f32(volume.size[axis]) - 1.001)),
			F32x8(0),
		)

		whole := (#simd[8]i32)(at)
		first[axis] = simd.to_array(whole)
		part[axis] = simd.to_array(at - F32x8(whole))
	}

	row := volume.size.x
	layer := volume.size.y * row
	lanes: [4][8]f32
	for lane in 0 ..< 8 {
		at := int(first[2][lane]) * layer + int(first[1][lane]) * row + int(first[0][lane])
		x, y, z := Cell(part[0][lane]), Cell(part[1][lane]), Cell(part[2][lane])

		between :: #force_inline proc(cells: [][4]f32, at: int, x: Cell) -> Cell {
			left, right := simd.from_array(cells[at]), simd.from_array(cells[at + 1])
			return left + (right - left) * x
		}

		near := between(volume.cells, at, x)
		near += (between(volume.cells, at + row, x) - near) * y
		far := between(volume.cells, at + layer, x)
		far += (between(volume.cells, at + layer + row, x) - far) * y
		for value, i in simd.to_array(near + (far - near) * z) {
			lanes[i][lane] = value
		}
	}
	for values, i in lanes {
		open[i] = simd.from_array(values)
	}
	return open
}
