package window

import "core:testing"
import cameras "src:camera"
import "src:tiled"
import "src:vmath"

@(private = "file")
WIDTH :: 320

@(private = "file")
HEIGHT :: 160

@(private = "file")
ASPECT :: f32(WIDTH) / HEIGHT

// The stored depth of what is `distance` ahead.
@(private = "file")
stored :: proc(distance: f32, camera: cameras.Camera) -> f32 {
	near := camera.near_plane if camera.near_plane > 0 else cameras.DEFAULT_NEAR
	far := camera.far_plane if camera.far_plane > 0 else cameras.DEFAULT_FAR
	return near * (far - distance) / (distance * (far - near))
}

@(private = "file")
read :: proc(relief: ^Relief, depth: []f32, camera: cameras.Camera, floor: Maybe(f32)) {
	tiles: tiled.Renderer
	assert(tiled.renderer_init(&tiles, 2))
	defer tiled.renderer_destroy(&tiles)
	relief_read(relief, &tiles, depth, WIDTH, HEIGHT, WIDTH, camera, floor)
}

// A wall ahead of the camera, whose left half is at `left` and right half at `right`.
@(private = "file")
wall :: proc(relief: ^Relief, camera: cameras.Camera, left, right: f32) {
	depth := make([]f32, WIDTH * HEIGHT, context.temp_allocator)
	for &value, i in depth {
		value = stored(left if i % WIDTH < WIDTH / 2 else right, camera)
	}
	read(relief, depth, camera, nil)
}

@(private = "file")
corner :: proc(relief: ^Relief, column, row: int) -> int {
	return row * relief.columns + column
}

@(private = "file")
near_to :: proc(a, b: [2]f32) -> bool {
	return abs(a.x - b.x) < 1e-3 && abs(a.y - b.y) < 1e-3
}

// Corners land where the renderer's own projection puts the points they show.
@(test)
test_corners_move_as_the_renderer_would_draw_them :: proc(t: ^testing.T) {
	// The second one leaves its planes to the renderer.
	for planes in ([2][2]f32{{0.1, 100}, {0, 0}}) {
		from := cameras.Camera {
			position   = {1, 2, 3},
			yaw        = 0.4,
			pitch      = -0.2,
			fov_y      = 1,
			near_plane = planes[0],
			far_plane  = planes[1],
		}
		relief: Relief
		defer relief_destroy(&relief)
		wall(&relief, from, 4, 4)
		same, same_ok := shift(&relief, from, ASPECT)
		testing.expect(t, same_ok && same.moved == nil, "the same view")
		testing.expect(t, near_to(same.turned[0], {0, 0}), "its first corner")
		testing.expect(t, near_to(same.turned[len(same.turned) - 1], {1, 1}), "its last corner")

		to := from
		to.position += {0.03, -0.02, 0.05}
		to.yaw += 0.1
		to.pitch += 0.05
		shifted, ok := shift(&relief, to, ASPECT)
		testing.expect(t, ok && shifted.moved != nil, "shifted")

		forward, up := cameras.direction(to)
		view := vmath.look_at(to.position, to.position + forward, up)
		clip := vmath.mul(vmath.perspective_reverse_z(1, ASPECT, 0.1, 100), view)
		start, _ := cameras.direction(from)
		middle := from.position + start * 4
		seen := vmath.mul(clip, vmath.Vec4{middle.x, middle.y, middle.z, 1})
		wanted := [2]f32{0.5 + seen.x / seen.w * 0.5, 0.5 - seen.y / seen.w * 0.5}
		center := corner(&relief, (relief.columns - 1) / 2, (relief.rows - 1) / 2)
		testing.expectf(
			t,
			near_to(shifted.moved[center], wanted),
			"the middle lands at %v, not %v",
			shifted.moved[center],
			wanted,
		)
	}
}

// Beside a near edge the picture follows only a little; without one, all the way.
@(test)
test_a_near_edge_holds_the_shift_back :: proc(t: ^testing.T) {
	from := cameras.Camera {
		fov_y      = 1,
		near_plane = 0.01,
		far_plane  = 100,
	}
	to := from
	to.position.x = 0.2
	moved_by :: proc(t: ^testing.T, relief: ^Relief, to: cameras.Camera) -> f32 {
		shifted, ok := shift(relief, to, ASPECT)
		testing.expect(t, ok, "shifted")
		right := corner(relief, relief.columns * 3 / 4, relief.rows / 2)
		return shifted.turned[right].x - shifted.moved[right].x
	}

	relief: Relief
	defer relief_destroy(&relief)
	wall(&relief, from, 20, 20)
	plain := moved_by(t, &relief, to)
	wall(&relief, from, 0.3, 20)
	held := moved_by(t, &relief, to)
	testing.expectf(t, plain > 0.003, "a far wall moves: %v", plain)
	testing.expectf(t, held < plain / 2, "held back: %v against %v", held, plain)

	to.yaw = 2
	_, ok := shift(&relief, to, ASPECT)
	testing.expect(t, !ok, "not from behind")
}

// What the moved picture is sure to cover shrinks on the side it moves away from.
@(test)
test_the_covered_part_ends_at_an_open_border :: proc(t: ^testing.T) {
	from := cameras.Camera {
		fov_y      = 1,
		near_plane = 0.01,
		far_plane  = 100,
	}
	relief: Relief
	defer relief_destroy(&relief)
	wall(&relief, from, 5, 5)
	to := from
	to.position.x = 0.3
	aside, _ := shift(&relief, to, ASPECT)
	low, high := covered_part(&relief, aside.moved)
	testing.expect(t, low.x == 0 && high.x < 0.99 && high.x > 0.9, "open on the right")
	to = from
	to.position.z = -0.3
	ahead, _ := shift(&relief, to, ASPECT)
	low, high = covered_part(&relief, ahead.moved)
	testing.expectf(t, low == 0 && high == 1, "closer covers all: %v to %v", low, high)
}

// Where nothing solid was drawn the floor counts, and the sky is far away.
@(test)
test_the_floor_has_a_distance :: proc(t: ^testing.T) {
	camera := cameras.Camera {
		position   = {0, 1, 0},
		fov_y      = 1,
		near_plane = 0.1,
		far_plane  = 50,
	}
	depth := make([]f32, WIDTH * HEIGHT, context.temp_allocator)
	relief: Relief
	defer relief_destroy(&relief)
	read(&relief, depth, camera, 0)
	bottom := relief.distances[corner(&relief, 0, relief.rows - 1)]
	testing.expectf(t, abs(bottom - 1 / 0.5463) < 0.01, "the floor is %v ahead", bottom)
	top := relief.distances[corner(&relief, 0, 0)]
	testing.expectf(t, abs(top - 50) < 0.1, "the sky is %v ahead", top)
}
