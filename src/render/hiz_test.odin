package render

import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import "src:vmath"

HIZ_TEST_LAYERS :: [4]f32{0, -0.5, -1, -1.5}

@(private = "file")
make_hiz_layered_quads :: proc(allocator := context.allocator) -> assets.Mesh {
	mesh := assets.Mesh {
		positions = make([dynamic]vmath.Vec3f, 0, allocator),
		normals   = make([dynamic]vmath.Vec3f, 0, allocator),
		uvs       = make([dynamic]vmath.Vec2f, 0, allocator),
		indices   = make([dynamic]u32, 0, allocator),
	}

	for z in HIZ_TEST_LAYERS {
		base := u32(len(mesh.positions))
		append(
			&mesh.positions,
			vmath.Vec3f{-1.5, -1.5, z},
			vmath.Vec3f{1.5, -1.5, z},
			vmath.Vec3f{1.5, 1.5, z},
			vmath.Vec3f{-1.5, 1.5, z},
		)
		append(
			&mesh.normals,
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
		)
		append(
			&mesh.uvs,
			vmath.Vec2f{0, 0},
			vmath.Vec2f{1, 0},
			vmath.Vec2f{1, 1},
			vmath.Vec2f{0, 1},
		)
		append(&mesh.indices, base, base + 1, base + 2, base, base + 2, base + 3)
	}
	return mesh
}

@(test)
test_tiled_hiz_matches_reference :: proc(t: ^testing.T) {
	mesh := make_hiz_layered_quads()
	defer assets.mesh_destroy(&mesh)
	texture, texture_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	with_hiz, with_hiz_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, with_hiz_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&with_hiz)
	without_hiz, without_hiz_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, without_hiz_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&without_hiz)

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	enabled_diagnostics: SceneRenderDiagnostics
	testing.expect(
		t,
		render_scene_tiled(
			&with_hiz,
			&mesh,
			&textures,
			{},
			camera,
			&renderer.state,
			false,
			.Diffuse,
			&enabled_diagnostics,
		),
		"Hi-Z render succeeds",
	)
	testing.expect(
		t,
		enabled_diagnostics.hiz_culled_camera_submissions > 0,
		"farther layered quads are rejected by Hi-Z",
	)

	renderer.state.use_hierarchical_z = false
	reference_diagnostics: SceneRenderDiagnostics
	testing.expect(
		t,
		render_scene_tiled(
			&without_hiz,
			&mesh,
			&textures,
			{},
			camera,
			&renderer.state,
			false,
			.Diffuse,
			&reference_diagnostics,
		),
		"reference render succeeds",
	)
	testing.expect_value(t, reference_diagnostics.hiz_culled_camera_submissions, u64(0))
	testing.expect(t, slice.equal(with_hiz.color, without_hiz.color), "Hi-Z color is exact")
	testing.expect(t, slice.equal(with_hiz.depth, without_hiz.depth), "Hi-Z depth is exact")
}
