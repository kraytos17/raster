package tiled

import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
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

TRANSPARENCY_WIDTH :: 96
TRANSPARENCY_HEIGHT :: 64
TRANSPARENCY_CENTER :: TRANSPARENCY_HEIGHT / 2 * TRANSPARENCY_WIDTH + TRANSPARENCY_WIDTH / 2

@(private = "file")
render_draws :: proc(
	t: ^testing.T,
	draws: []Draw,
	workers: int,
	deferred: bool,
	shading: shade.Shading,
) -> framebuffer.Framebuffer {
	state: State
	testing.expect(t, state_init(&state, workers), "state init")
	defer state_destroy(&state)
	state.use_deferred_shading = deferred
	fb, err := framebuffer.init_ex(TRANSPARENCY_WIDTH, TRANSPARENCY_HEIGHT, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	cam := camera.Camera {
		position = {0, 0, 3},
	}
	testing.expect(t, draw(&fb, draws, cam, &state, false, shading, true), "draw")
	framebuffer.tonemap(&fb)
	return fb
}

@(private = "file")
expect_same_frame :: proc(
	t: ^testing.T,
	a, b: ^framebuffer.Framebuffer,
	what: string,
	loc := #caller_location,
) {
	differing := 0
	for color, i in a.color {
		if color != b.color[i] || a.depth[i] != b.depth[i] {
			differing += 1
		}
	}
	for value, i in a.hdr {
		if value != b.hdr[i] {
			differing += 1
		}
	}
	testing.expectf(t, differing == 0, "%s: %d values differ", what, differing, loc = loc)
}

// Blended surfaces composite back to front whatever order they are listed in,
// write no depth and do not hide opaque surfaces listed after them.
@(test)
test_blended_draws_composite_back_to_front :: proc(t: ^testing.T) {
	back := draws_triangle(-0.3, -0.2)
	front := draws_triangle(0.2, 0.2)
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
	far := Draw {
		mesh = &back,
		textures = {base = &red},
		material = blend,
	}
	near := Draw {
		mesh = &front,
		textures = {base = &green},
		material = blend,
	}
	solid := Draw {
		mesh = &back,
		textures = {base = &red},
		material = pbr.material_default(),
	}

	for workers in ([]int{1, 4}) {
		for deferred in ([]bool{true, false}) {
			sorted := render_draws(t, {far, near}, workers, deferred, .Pbr)
			reversed := render_draws(t, {near, far}, workers, deferred, .Pbr)
			defer framebuffer.destroy(&sorted)
			defer framebuffer.destroy(&reversed)
			expect_same_frame(t, &sorted, &reversed, "blend draw order")
			testing.expect_value(t, sorted.depth[TRANSPARENCY_CENTER], 0)
			testing.expect(
				t,
				sorted.hdr[TRANSPARENCY_CENTER * 3 + 1] > sorted.hdr[TRANSPARENCY_CENTER * 3],
				"the near green surface dominates",
			)

			under := render_draws(t, {solid, near}, workers, deferred, .Pbr)
			over := render_draws(t, {near, solid}, workers, deferred, .Pbr)
			defer framebuffer.destroy(&under)
			defer framebuffer.destroy(&over)
			expect_same_frame(t, &under, &over, "blend listed before opaque")
		}
	}
}

// A cut-out pixel neither shows nor hides anything behind it.
@(test)
test_masked_holes_show_what_is_behind :: proc(t: ^testing.T) {
	back := draws_triangle(-0.3, -0.2)
	front := draws_triangle(0.2, 0.2)
	defer meshes.destroy(&back)
	defer meshes.destroy(&front)
	red, red_err := texture.init(1, 1, []u32{0xFFFF4020}, .Tiled_4x4, .Srgb)
	hole, hole_err := texture.init(1, 1, []u32{0x0020FF40}, .Tiled_4x4, .Srgb)
	green, green_err := texture.init(1, 1, []u32{0xFF20FF40}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, red_err, texture.Error.None)
	testing.expect_value(t, hole_err, texture.Error.None)
	testing.expect_value(t, green_err, texture.Error.None)
	defer texture.destroy(&red)
	defer texture.destroy(&hole)
	defer texture.destroy(&green)

	mask := pbr.material_default()
	mask.alpha_mode = .Mask
	mask.alpha_cutoff = 0.5
	solid := Draw {
		mesh = &back,
		textures = {base = &red},
		material = pbr.material_default(),
	}
	holed := Draw {
		mesh = &front,
		textures = {base = &hole},
		material = mask,
	}
	whole := Draw {
		mesh = &front,
		textures = {base = &green},
		material = mask,
	}

	for workers in ([]int{1, 4}) {
		for deferred in ([]bool{true, false}) {
			for shading in ([]shade.Shading{.Pbr, .Diffuse}) {
				alone := render_draws(t, {solid}, workers, deferred, shading)
				through := render_draws(t, {holed, solid}, workers, deferred, shading)
				covered := render_draws(t, {whole, solid}, workers, deferred, shading)
				defer framebuffer.destroy(&alone)
				defer framebuffer.destroy(&through)
				defer framebuffer.destroy(&covered)
				expect_same_frame(t, &alone, &through, "mask hole")
				testing.expect(
					t,
					covered.depth[TRANSPARENCY_CENTER] > alone.depth[TRANSPARENCY_CENTER],
					"a kept mask pixel writes its depth",
				)
			}
		}
	}
}
