package tiled

import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:texture"
import "src:vmath"

@(private = "file")
draws_triangle :: proc(z, offset: f32) -> meshes.Mesh {
	mesh: meshes.Mesh
	append(
		&mesh.positions,
		vmath.Vec3{offset - 0.8, -0.8, z},
		vmath.Vec3{offset + 0.8, -0.8, z},
		vmath.Vec3{offset, 0.8, z},
	)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0.5, 1})
	append(&mesh.indices, 0, 1, 2)
	return mesh
}

// Tiles a mesh leaves behind must be cleared again, while untouched ones may be
// skipped: reusing a framebuffer matches rendering into a fresh one.
@(test)
test_reused_framebuffer_leaves_no_ghost_after_tonemap :: proc(t: ^testing.T) {
	left := draws_triangle(0, -1.2)
	right := draws_triangle(0, 1.2)
	defer meshes.destroy(&left)
	defer meshes.destroy(&right)
	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)

	cam := camera.Camera {
		position = {0, 0, 3},
	}
	state: State
	testing.expect(t, state_init(&state, 4), "state init")
	defer state_destroy(&state)
	reused, reused_err := framebuffer.init_ex(96, 64, true)
	fresh, fresh_err := framebuffer.init_ex(96, 64, true)
	testing.expect_value(t, reused_err, framebuffer.Error.None)
	testing.expect_value(t, fresh_err, framebuffer.Error.None)
	defer framebuffer.destroy(&reused)
	defer framebuffer.destroy(&fresh)

	render :: proc(
		t: ^testing.T,
		fb: ^framebuffer.Framebuffer,
		mesh: ^meshes.Mesh,
		white: ^texture.Texture,
		cam: camera.Camera,
		state: ^State,
	) {
		draws := [1]Draw {
			{mesh = mesh, textures = {base = white}, material = pbr.material_default()},
		}
		testing.expect(t, draw(fb, draws[:], cam, state, false, .Pbr, true), "draw")
		framebuffer.tonemap(fb)
	}

	render(t, &reused, &left, &white, cam, &state)
	// The second frame vacates the left tiles; the third can skip them.
	render(t, &reused, &right, &white, cam, &state)
	render(t, &reused, &right, &white, cam, &state)
	render(t, &fresh, &right, &white, cam, &state)

	differing := 0
	for color, i in reused.color {
		if color != fresh.color[i] || reused.depth[i] != fresh.depth[i] {
			differing += 1
		}
	}
	testing.expect_value(t, differing, 0)
}

// A batched pass over overlapping draws, the second alpha-blended over the
// first, must composite exactly like one tiled.draw_mesh call per draw.
@(test)
test_scene_tiled_draws_matches_sequential_draws :: proc(t: ^testing.T) {
	back := draws_triangle(-0.3, -0.25)
	front := draws_triangle(0.2, 0.25)
	defer meshes.destroy(&back)
	defer meshes.destroy(&front)

	red, red_err := texture.init(1, 1, []u32{0xFFFF4020}, .Tiled_4x4, .Srgb)
	green, green_err := texture.init(1, 1, []u32{0xFF20FF40}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, red_err, texture.Error.None)
	testing.expect_value(t, green_err, texture.Error.None)
	defer texture.destroy(&red)
	defer texture.destroy(&green)

	blend := pbr.material_default()
	blend.alpha_mode = .Blend
	blend.alpha = 0.5
	draws := [2]Draw {
		{mesh = &back, textures = {base = &red}, material = pbr.material_default()},
		{mesh = &front, textures = {base = &green}, material = blend},
	}
	cam := camera.Camera {
		position = {0, 0, 3},
	}

	for workers in ([]int{1, 4}) {
		for deferred in ([]bool{true, false}) {
			state: State
			testing.expect(t, state_init(&state, workers), "state init")
			defer state_destroy(&state)
			state.use_deferred_shading = deferred
			batched, batched_err := framebuffer.init_ex(96, 64, true)
			sequential, sequential_err := framebuffer.init_ex(96, 64, true)
			testing.expect_value(t, batched_err, framebuffer.Error.None)
			testing.expect_value(t, sequential_err, framebuffer.Error.None)
			defer framebuffer.destroy(&batched)
			defer framebuffer.destroy(&sequential)

			testing.expect(
				t,
				draw(&batched, draws[:], cam, &state, false, .Pbr, true),
				"batched draws",
			)
			for &draw, i in draws {
				testing.expect(
					t,
					draw_mesh(
						&sequential,
						draw.mesh,
						&draw.textures,
						draw.material,
						cam,
						&state,
						false,
						.Pbr,
						clear_framebuffer = i == 0,
					),
					"sequential draw",
				)
			}

			differing, covered := 0, 0
			for color, i in batched.color {
				if color != sequential.color[i] || batched.depth[i] != sequential.depth[i] {
					differing += 1
				}
				if batched.depth[i] != 0 {
					covered += 1
				}
			}
			for value, i in batched.hdr {
				if value != sequential.hdr[i] {
					differing += 1
				}
			}
			testing.expect_value(t, differing, 0)
			testing.expect(t, covered > 0, "draws cover pixels")
		}
	}
}
