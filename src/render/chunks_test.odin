package render

import cm "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"
import "src:memory"
import tx "src:memory/texture"
import "src:vmath"

@(private = "file")
is_finite_vec3 :: proc(v: vmath.Vec3) -> bool {
	return is_finite_f32(v.x) && is_finite_f32(v.y) && is_finite_f32(v.z)
}

@(private = "file")
is_finite_f32 :: proc(x: f32) -> bool {
	return !cm.is_nan(x) && !cm.is_inf(x)
}

// Mirrors test_scene.cpp chunk cases: offscreen rejection counts,
// boundary-crossing clip counts, chunked-vs-whole bit identity, and the
// displaced-mesh all-rejected case.

@(private = "file")
make_single_triangle_mesh :: proc(
	positions: [3]vmath.Vec3,
	allocator := context.allocator,
) -> assets.Mesh {
	mesh := assets.Mesh {
		positions = make([dynamic]vmath.Vec3, 0, allocator),
		normals   = make([dynamic]vmath.Vec3, 0, allocator),
		uvs       = make([dynamic]vmath.Vec2, 0, allocator),
		indices   = make([dynamic]u32, 0, allocator),
	}
	for position in positions {
		append(&mesh.positions, position)
		append(&mesh.normals, vmath.Vec3{0, 0, 1})
		append(&mesh.uvs, vmath.Vec2{0.5, 0.5})
	}
	append(&mesh.indices, 0, 1, 2)
	return mesh
}

@(private = "file")
make_white_texture :: proc(t: ^testing.T) -> tx.Texture2D {
	tex, err := tx.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, err, tx.Error.None)
	return tex
}

@(test)
test_offscreen_triangle_counts_reject :: proc(t: ^testing.T) {
	mesh := make_single_triangle_mesh({{1000, 0, 0}, {1001, 0, 0}, {1000, 1, 0}})
	defer assets.mesh_destroy(&mesh)
	texture := make_white_texture(t)
	defer tx.destroy(&texture)
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	fb, fb_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	diagnostics: floor.Stats
	testing.expect(
		t,
		scene_diffuse(
			&fb,
			&mesh,
			&texture,
			camera,
			&shadow,
			&prepared,
			false,
			&diagnostics,
			nil,
			{},
		),
		"serial offscreen render ok",
	)
	testing.expect_value(t, diagnostics.source_triangles, u64(1))
	testing.expect_value(t, diagnostics.frustum_rejected_triangles, u64(1))
	testing.expect_value(t, diagnostics.clipped_triangles, u64(0))
	testing.expect_value(t, diagnostics.prepared_triangles, u64(0))
	testing.expect_value(t, diagnostics.rasterized_triangle_submissions, u64(0))
	testing.expect_value(t, diagnostics.source_chunks, u64(0))
	testing.expect_value(t, diagnostics.frustum_rejected_chunks, u64(0))
	for pixel in fb.color {
		testing.expect_value(t, pixel, tiled.SCENE_CLEAR_COLOR)
	}

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 2))
	defer tiled.tile_renderer_destroy(&renderer)
	tiled_diagnostics: floor.Stats
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	testing.expect(
		t,
		tiled.scene_tiled(
			&fb,
			&mesh,
			&textures,
			{},
			camera,
			&renderer.state,
			false,
			.Diffuse,
			&tiled_diagnostics,
			nil,
			{},
		),
		"tiled offscreen render ok",
	)
	testing.expect_value(t, tiled_diagnostics.source_triangles, u64(1))
	testing.expect_value(t, tiled_diagnostics.frustum_rejected_triangles, u64(1))
	testing.expect_value(t, tiled_diagnostics.prepared_triangles, u64(0))
	testing.expect_value(t, tiled_diagnostics.rasterized_triangle_submissions, u64(0))
}

@(test)
test_boundary_triangle_counts_clip :: proc(t: ^testing.T) {
	mesh := make_single_triangle_mesh({{1, -1, 0}, {4, -1, 0}, {2.5, 2, 0}})
	defer assets.mesh_destroy(&mesh)
	texture := make_white_texture(t)
	defer tx.destroy(&texture)
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	fb, fb_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	diagnostics: floor.Stats
	testing.expect(
		t,
		scene_diffuse(
			&fb,
			&mesh,
			&texture,
			camera,
			&shadow,
			&prepared,
			false,
			&diagnostics,
			nil,
			{},
		),
		"serial boundary render ok",
	)
	testing.expect_value(t, diagnostics.source_triangles, u64(1))
	testing.expect_value(t, diagnostics.frustum_rejected_triangles, u64(0))
	testing.expect_value(t, diagnostics.clipped_triangles, u64(1))
	testing.expect(t, diagnostics.prepared_triangles > 0, "clipped fan prepares triangles")
	testing.expect_value(
		t,
		diagnostics.prepared_triangles,
		diagnostics.rasterized_triangle_submissions,
	)

	visible := 0
	for pixel in fb.color {
		if pixel != tiled.SCENE_CLEAR_COLOR {
			visible += 1
		}
	}
	testing.expect(t, visible > 20, "boundary triangle covers pixels")
}

@(test)
test_chunked_matches_serial_bit_identical :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)
	texture := make_white_texture(t)
	defer tx.destroy(&texture)
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	chunks := assets.make_scene_chunks(&mesh, 32)
	defer delete(chunks)
	testing.expect(t, len(chunks) > 1, "sphere splits into chunks")
	for chunk in chunks {
		testing.expect(t, chunk.triangle_count <= 32, "chunk size bound")
		testing.expect(t, chunk.bounds_radius >= 0, "non-negative radius")
		testing.expect(t, is_finite_vec3(chunk.bounds_center), "finite center")
		testing.expect(t, is_finite_f32(chunk.bounds_radius), "finite radius")
		testing.expect_value(t, assets.chunk_distance_to(chunk, chunk.bounds_center), f32(0))
	}
	testing.expect(
		t,
		assets.valid_scene_chunks(chunks[:], len(mesh.indices) / 3),
		"chunks cover the mesh",
	)

	render_serial :: proc(
		t: ^testing.T,
		mesh: ^assets.Mesh,
		tex: ^tx.Texture2D,
		cam: camera.FREE_LOOK_CAMERA,
		chunks: []assets.SceneChunk,
	) -> (
		frame: memory.Framebuffer,
		diagnostics: floor.Stats,
	) {
		fb, fb_err := memory.framebuffer_init(80, 64)
		testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
		shadow := floor.shadow_map_init()
		defer floor.shadow_map_destroy(&shadow)
		prepared: [dynamic]floor.Prepared_Triangle
		defer delete(prepared)
		testing.expect(
			t,
			scene_diffuse(
				&fb,
				mesh,
				tex,
				cam,
				&shadow,
				&prepared,
				true,
				&diagnostics,
				chunks,
				cam.position,
			),
			"serial chunked render ok",
		)
		return fb, diagnostics
	}

	whole_frame, whole_stats := render_serial(t, &mesh, &texture, camera, nil)
	defer memory.framebuffer_destroy(&whole_frame)
	chunked_frame, chunked_stats := render_serial(t, &mesh, &texture, camera, chunks[:])
	defer memory.framebuffer_destroy(&chunked_frame)
	testing.expect(
		t,
		slice.equal(whole_frame.color, chunked_frame.color),
		"serial whole == serial chunked",
	)
	testing.expect(t, slice.equal(whole_frame.depth, chunked_frame.depth), "depth matches too")
	testing.expect_value(t, chunked_stats.source_chunks, u64(len(chunks)))
	testing.expect_value(t, chunked_stats.frustum_rejected_chunks, u64(0))
	testing.expect_value(t, chunked_stats.prepared_triangles, whole_stats.prepared_triangles)
	testing.expect_value(
		t,
		chunked_stats.rasterized_triangle_submissions,
		whole_stats.rasterized_triangle_submissions,
	)

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 2))
	defer tiled.tile_renderer_destroy(&renderer)
	tiled_frame, tiled_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_frame)
	tiled_diagnostics: floor.Stats
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	testing.expect(
		t,
		tiled.scene_tiled(
			&tiled_frame,
			&mesh,
			&textures,
			{},
			camera,
			&renderer.state,
			true,
			.Diffuse,
			&tiled_diagnostics,
			chunks[:],
			camera.position,
		),
		"tiled render ok",
	)
	testing.expect(t, slice.equal(tiled_frame.color, whole_frame.color), "tiled matches serial")
	testing.expect_value(t, tiled_diagnostics.prepared_triangles, whole_stats.prepared_triangles)
	testing.expect_value(t, tiled_diagnostics.source_chunks, u64(len(chunks)))
	testing.expect_value(t, tiled_diagnostics.frustum_rejected_chunks, u64(0))
}

@(test)
test_displaced_mesh_rejects_all_chunks :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)
	for &position in mesh.positions {
		position.x += 10000
	}
	texture := make_white_texture(t)
	defer tx.destroy(&texture)
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	chunks := assets.make_scene_chunks(&mesh, 32)
	defer delete(chunks)
	testing.expect(t, len(chunks) > 0, "displaced mesh still chunks")

	fb, fb_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	diagnostics: floor.Stats
	testing.expect(
		t,
		scene_diffuse(
			&fb,
			&mesh,
			&texture,
			camera,
			&shadow,
			&prepared,
			false,
			&diagnostics,
			chunks[:],
			camera.position,
		),
		"displaced render ok",
	)
	testing.expect_value(t, diagnostics.source_chunks, u64(len(chunks)))
	testing.expect_value(t, diagnostics.frustum_rejected_chunks, u64(len(chunks)))
	testing.expect_value(t, diagnostics.source_triangles, u64(0))
	testing.expect_value(t, diagnostics.clipped_triangles, u64(0))
	testing.expect_value(t, diagnostics.prepared_triangles, u64(0))
	testing.expect_value(t, diagnostics.rasterized_triangle_submissions, u64(0))
	for pixel in fb.color {
		testing.expect_value(t, pixel, tiled.SCENE_CLEAR_COLOR)
	}

	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 2))
	defer tiled.tile_renderer_destroy(&renderer)
	tiled_fb, tiled_err := memory.framebuffer_init(80, 64)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_fb)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	tiled_stats: floor.Stats
	testing.expect(
		t,
		tiled.scene_tiled(
			&tiled_fb,
			&mesh,
			&textures,
			{},
			camera,
			&renderer.state,
			true,
			.Diffuse,
			&tiled_stats,
			chunks[:],
			camera.position,
		),
		"displaced tiled render ok",
	)
	testing.expect_value(t, tiled_stats.source_chunks, u64(len(chunks)))
	testing.expect_value(t, tiled_stats.frustum_rejected_chunks, u64(len(chunks)))
	testing.expect_value(t, tiled_stats.source_triangles, u64(0))
	testing.expect_value(t, tiled_stats.prepared_triangles, u64(0))
	for pixel in tiled_fb.color {
		testing.expect_value(t, pixel, tiled.SCENE_CLEAR_COLOR)
	}
}
