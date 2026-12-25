package render

import cm "core:math"
import "core:slice"
import "core:testing"
import "src:asset"
import cameras "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:shade"
import shadows "src:shadow"
import src_texture "src:texture"
import "src:tiled"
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
) -> meshes.Mesh {
	mesh := meshes.Mesh {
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
make_white_texture :: proc(t: ^testing.T) -> src_texture.Texture {
	tex, err := src_texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, err, src_texture.Error.None)
	return tex
}

@(test)
test_offscreen_triangle_counts_reject :: proc(t: ^testing.T) {
	mesh := make_single_triangle_mesh({{1000, 0, 0}, {1001, 0, 0}, {1000, 1, 0}})
	defer meshes.destroy(&mesh)
	texture := make_white_texture(t)
	defer src_texture.destroy(&texture)
	camera := cameras.Camera {
		position = {0, 0, 3.5},
	}

	fb, fb_err := framebuffer.init(80, 64)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	diagnostics: shade.Stats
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

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2))
	defer tiled.renderer_destroy(&renderer)
	tiled_diagnostics: shade.Stats
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	testing.expect(
		t,
		tiled.draw_mesh(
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
	defer meshes.destroy(&mesh)
	texture := make_white_texture(t)
	defer src_texture.destroy(&texture)
	camera := cameras.Camera {
		position = {0, 0, 3.5},
	}

	fb, fb_err := framebuffer.init(80, 64)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	diagnostics: shade.Stats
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
	mesh, mesh_err := meshes.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, asset.Error.None)
	defer meshes.destroy(&mesh)
	texture := make_white_texture(t)
	defer src_texture.destroy(&texture)
	camera := cameras.Camera {
		position = {0, 0, 3.5},
	}

	chunks := meshes.make_chunks(&mesh, 32)
	defer delete(chunks)
	testing.expect(t, len(chunks) > 1, "sphere splits into chunks")
	for chunk in chunks {
		testing.expect(t, chunk.triangle_count <= 32, "chunk size bound")
		testing.expect(t, chunk.bounds_radius >= 0, "non-negative radius")
		testing.expect(t, is_finite_vec3(chunk.bounds_center), "finite center")
		testing.expect(t, is_finite_f32(chunk.bounds_radius), "finite radius")
		testing.expect_value(t, meshes.distance_to(chunk, chunk.bounds_center), f32(0))
	}
	testing.expect(
		t,
		meshes.valid_chunks(chunks[:], len(mesh.indices) / 3),
		"chunks cover the mesh",
	)

	render_serial :: proc(
		t: ^testing.T,
		mesh: ^meshes.Mesh,
		tex: ^src_texture.Texture,
		cam: cameras.Camera,
		chunks: []meshes.Chunk,
	) -> (
		frame: framebuffer.Framebuffer,
		diagnostics: shade.Stats,
	) {
		fb, fb_err := framebuffer.init(80, 64)
		testing.expect_value(t, fb_err, framebuffer.Error.None)
		shadow := shadows.init()
		defer shadows.destroy(&shadow)
		prepared: [dynamic]shade.Prepared_Triangle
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
	defer framebuffer.destroy(&whole_frame)
	chunked_frame, chunked_stats := render_serial(t, &mesh, &texture, camera, chunks[:])
	defer framebuffer.destroy(&chunked_frame)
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

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2))
	defer tiled.renderer_destroy(&renderer)
	tiled_frame, tiled_err := framebuffer.init(80, 64)
	testing.expect_value(t, tiled_err, framebuffer.Error.None)
	defer framebuffer.destroy(&tiled_frame)
	tiled_diagnostics: shade.Stats
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	testing.expect(
		t,
		tiled.draw_mesh(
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
	mesh, mesh_err := meshes.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, asset.Error.None)
	defer meshes.destroy(&mesh)
	for &position in mesh.positions {
		position.x += 10000
	}
	texture := make_white_texture(t)
	defer src_texture.destroy(&texture)
	camera := cameras.Camera {
		position = {0, 0, 3.5},
	}

	chunks := meshes.make_chunks(&mesh, 32)
	defer delete(chunks)
	testing.expect(t, len(chunks) > 0, "displaced mesh still chunks")

	fb, fb_err := framebuffer.init(80, 64)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	diagnostics: shade.Stats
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

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2))
	defer tiled.renderer_destroy(&renderer)
	tiled_fb, tiled_err := framebuffer.init(80, 64)
	testing.expect_value(t, tiled_err, framebuffer.Error.None)
	defer framebuffer.destroy(&tiled_fb)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	tiled_stats: shade.Stats
	testing.expect(
		t,
		tiled.draw_mesh(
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
