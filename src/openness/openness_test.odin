package openness

import "core:math"
import "core:simd"
import "core:testing"
import meshes "src:mesh"
import "src:vmath"

@(private = "file")
append_square :: proc(mesh: ^meshes.Mesh, middle, side, up: vmath.Vec3) {
	first := u32(len(mesh.positions))
	append(
		&mesh.positions,
		middle - side - up,
		middle + side - up,
		middle + side + up,
		middle - side + up,
	)
	append(&mesh.indices, first, first + 1, first + 2, first, first + 2, first + 3)
}

// A box 2 wide and 0.8 high on the ground, with or without a lid.
@(private = "file")
make_box :: proc(lid: bool) -> (mesh: meshes.Mesh) {
	append_square(&mesh, {0, 0, 0}, {1, 0, 0}, {0, 0, 1})
	for side in ([2]f32{-1, 1}) {
		append_square(&mesh, {side, 0.4, 0}, {0, 0, 1}, {0, 0.4, 0})
		append_square(&mesh, {0, 0.4, side}, {1, 0, 0}, {0, 0.4, 0})
	}
	if lid {
		append_square(&mesh, {0, 0.8, 0}, {1, 0, 0}, {0, 0, 1})
	}
	return mesh
}

// What a surface at `position` that faces `normal` sees toward `direction`, as a part
// of what it would see with nothing around it.
@(private = "file")
seen :: proc(volume: ^Volume, position, normal, direction: vmath.Vec3) -> f32 {
	open := sample8(volume, {position.x, position.y, position.z})
	share := simd.extract(open[0], 0)
	for axis in 0 ..< 3 {
		share += simd.extract(open[axis + 1], 0) * direction[axis]
	}
	return share / (0.5 + 0.75 * vmath.dot(normal, direction))
}

@(test)
test_a_lone_floor_hides_nothing_above_it :: proc(t: ^testing.T) {
	mesh: meshes.Mesh
	defer meshes.destroy(&mesh)
	append_square(&mesh, {0, 0, 0}, {5, 0, 0}, {0, 0, 5})
	volume := build({&mesh})
	defer destroy(&volume)
	UP :: vmath.Vec3{0, 1, 0}
	for angle in ([3]f32{0, 30, 60}) {
		slant := math.to_radians(angle)
		direction := vmath.Vec3{math.sin(slant), math.cos(slant), 0}
		share := seen(&volume, {0, volume.cell, 0}, UP, direction)
		testing.expectf(t, abs(share - 1) < 0.1, "%v degrees from upright: %.3f", angle, share)
	}
}

@(test)
test_walls_and_lids_hide_the_surroundings :: proc(t: ^testing.T) {
	inside := vmath.Vec3{0, 0.1, 0}
	closed := make_box(true)
	defer meshes.destroy(&closed)
	volume := build({&closed})
	for direction in ([]vmath.Vec3{{0, 1, 0}, {1, 0, 0}, {0, 0, -1}}) {
		share := seen(&volume, inside, direction, direction)
		testing.expectf(t, abs(share) < 0.05, "closed box toward %v: %.3f", direction, share)
	}
	destroy(&volume)

	open := make_box(false)
	defer meshes.destroy(&open)
	volume = build({&open})
	defer destroy(&volume)
	// From there the opening is a square 0.7 up that reaches 1 to each side: 0.234 of all
	// directions, whose mean leans 0.179 upward.
	up := seen(&volume, inside, {0, 1, 0}, {0, 1, 0})
	testing.expectf(t, abs(up - (0.234 + 3 * 0.179) / 1.25) < 0.05, "upward: %.3f", up)
	sideways := seen(&volume, inside, {1, 0, 0}, {1, 0, 0})
	testing.expectf(t, abs(sideways - 0.234 / 1.25) < 0.05, "sideways: %.3f", sideways)
}

@(test)
test_meshes_without_extent_make_no_volume :: proc(t: ^testing.T) {
	none, point: meshes.Mesh
	defer meshes.destroy(&point)
	append(&point.positions, vmath.Vec3{1, 2, 3}, vmath.Vec3{1, 2, 3}, vmath.Vec3{1, 2, 3})
	append(&point.indices, 0, 1, 2)
	for casters in ([][]^meshes.Mesh{{}, {&none}, {&point}}) {
		volume := build(casters)
		testing.expect(t, volume.cells == nil, "no cells")
	}
}

// Pixels beside a triangle carry any position.
@(test)
test_positions_off_the_grid_are_safe :: proc(t: ^testing.T) {
	mesh := make_box(true)
	defer meshes.destroy(&mesh)
	volume := build({&mesh})
	defer destroy(&volume)
	odd := F32x8_Test{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), 1e30, -1e30, 0, 5, -5}
	open := sample8(&volume, {odd, odd, odd})
	for values in open {
		for value in simd.to_array(values) {
			testing.expect(t, value >= -3 && value <= 3, "a value from the grid")
		}
	}
}

@(private = "file")
F32x8_Test :: #simd[8]f32
