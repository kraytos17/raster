package tiled

import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:texture"
import "src:vmath"

// A camera jittered by whole pixels draws the same picture moved by them.
@(test)
test_camera_jitter_moves_the_picture_by_pixels :: proc(t: ^testing.T) {
	WIDTH :: 96
	HEIGHT :: 64
	mesh: meshes.Mesh
	defer meshes.destroy(&mesh)
	append(
		&mesh.positions,
		vmath.Vec3{-0.6, -0.5, 0},
		vmath.Vec3{0.7, -0.4, 0},
		vmath.Vec3{0.1, 0.6, 0},
	)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0.5, 1})
	append(&mesh.indices, 0, 1, 2)
	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)

	state: State
	testing.expect(t, state_init(&state, 2), "state init")
	defer state_destroy(&state)
	covered: [2][WIDTH * HEIGHT]bool
	for jitter, i in ([2][2]f32{{0, 0}, {3, 2}}) {
		fb, err := framebuffer.init_ex(WIDTH, HEIGHT, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		cam := camera.Camera {
			position = {0, 0, 3},
			jitter   = jitter,
		}
		draws := [1]Draw {
			{mesh = &mesh, textures = { slots = #partial {.Base_Color = &white} }, material = pbr.material_default()},
		}
		testing.expect(t, draw(&fb, draws[:], cam, &state, {.Pbr, false, true, 0, 0, nil}), "draw")
		for depth, pixel in fb.depth {
			covered[i][pixel] = depth != 0
		}
	}

	total, differing := 0, 0
	for y in 0 ..< HEIGHT - 2 {
		for x in 0 ..< WIDTH - 3 {
			still := covered[0][y * WIDTH + x]
			total += int(still)
			differing += int(still != covered[1][(y + 2) * WIDTH + x + 3])
		}
	}
	testing.expectf(t, total > 80, "the triangle shows: %d pixels", total)
	// Rounding can only move pixels that sit on an edge.
	testing.expectf(t, differing <= 4, "%d of %d pixels did not move with it", differing, total)
}
