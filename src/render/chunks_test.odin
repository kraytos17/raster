package render

import "core:math"
import "core:slice"
import "core:testing"
import cameras "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"
import "src:vmath"

@(private = "file")
CAMERA :: cameras.Camera {
	position = {0, 0, 3.5},
}

@(private = "file")
Run :: struct {
	serial, tiled:             framebuffer.Framebuffer,
	serial_stats, tiled_stats: shade.Stats,
}

@(private = "file")
run_destroy :: proc(run: ^Run) {
	framebuffer.destroy(&run.serial)
	framebuffer.destroy(&run.tiled)
}

// Renders `mesh` in diffuse shading through the serial and the tiled path and
// expects both to show the same picture.
@(private = "file")
render_both :: proc(
	t: ^testing.T,
	mesh: ^meshes.Mesh,
	chunks: []meshes.Chunk = nil,
	loc := #caller_location,
) -> (
	run: Run,
) {
	white := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&white)
	err, tiled_err: framebuffer.Error
	run.serial, err = framebuffer.init(80, 64)
	run.tiled, tiled_err = framebuffer.init(80, 64)
	testing.expect_value(t, err, framebuffer.Error.None, loc = loc)
	testing.expect_value(t, tiled_err, framebuffer.Error.None, loc = loc)

	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	ok := scene_diffuse(
		&run.serial,
		mesh,
		&white,
		CAMERA,
		&shadow,
		&prepared,
		true,
		&run.serial_stats,
		chunks,
	)
	testing.expect(t, ok, "serial render", loc = loc)

	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), loc = loc)
	defer tiled.renderer_destroy(&renderer)
	textures := tiled.Pbr_Scene_Textures {
		slots = #partial {.Base_Color = &white},
	}
	ok = tiled.draw_mesh(
		&run.tiled,
		{mesh, textures, {}, chunks},
		CAMERA,
		&renderer.state,
		{.Diffuse, true, true, 0, 0, &run.tiled_stats},
	)
	testing.expect(t, ok, "tiled render", loc = loc)
	testing.expect(t, slice.equal(run.serial.color, run.tiled.color), "tiled color", loc = loc)
	testing.expect(t, slice.equal(run.serial.depth, run.tiled.depth), "tiled depth", loc = loc)
	return
}

@(test)
test_triangle_outside_or_across_the_frustum_is_rejected_or_clipped :: proc(t: ^testing.T) {
	cases := [?]struct {
		name:              string,
		positions:         [3]vmath.Vec3,
		rejected, clipped: u64,
		visible:           bool,
	} {
		{"offscreen", {{1000, 0, 0}, {1001, 0, 0}, {1000, 1, 0}}, 1, 0, false},
		{"across the edge", {{1, -1, 0}, {4, -1, 0}, {2.5, 2, 0}}, 0, 1, true},
	}
	for c in cases {
		mesh := make_test_triangle({0, 0, 1}, false)
		defer meshes.destroy(&mesh)
		for position, i in c.positions {
			mesh.positions[i] = position
		}

		run := render_both(t, &mesh)
		defer run_destroy(&run)
		for stats in ([]shade.Stats{run.serial_stats, run.tiled_stats}) {
			testing.expectf(t, stats.source_triangles == 1, "%s: %v", c.name, stats)
			testing.expectf(
				t,
				stats.frustum_rejected_triangles == c.rejected,
				"%s: %v",
				c.name,
				stats,
			)
			testing.expectf(
				t,
				(stats.rasterized_triangle_submissions > 0) == c.visible,
				"%s: %v",
				c.name,
				stats,
			)
		}
		testing.expectf(
			t,
			run.serial_stats.clipped_triangles == c.clipped,
			"%s: %v",
			c.name,
			run.serial_stats,
		)
		drawn := 0
		for pixel in run.serial.color {
			drawn += int(pixel != tiled.SCENE_CLEAR_COLOR)
		}
		testing.expectf(t, (drawn > 20) == c.visible, "%s: %d pixels drawn", c.name, drawn)
	}
}

// Drawing a mesh chunk by chunk changes neither pixels nor triangle counts.
@(test)
test_chunked_render_matches_whole_mesh :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	chunks := meshes.make_chunks(&mesh, 32)
	defer delete(chunks)
	testing.expect(t, len(chunks) > 1, "sphere splits into chunks")
	testing.expect(t, meshes.valid_chunks(chunks[:], len(mesh.indices) / 3), "chunks cover")
	for chunk in chunks {
		testing.expectf(t, chunk.triangle_count <= 32, "oversized %v", chunk)
		bounds := chunk.bounds_radius + chunk.bounds_center.x
		bounds += chunk.bounds_center.y + chunk.bounds_center.z
		testing.expectf(t, !math.is_nan(bounds) && !math.is_inf(bounds), "bounds %v", chunk)
		testing.expectf(t, chunk.bounds_radius >= 0, "negative radius %v", chunk)
	}

	whole := render_both(t, &mesh)
	defer run_destroy(&whole)
	chunked := render_both(t, &mesh, chunks[:])
	defer run_destroy(&chunked)
	testing.expect(t, same_color(whole.serial, chunked.serial), "chunked color")
	testing.expect(t, slice.equal(whole.serial.depth, chunked.serial.depth), "chunked depth")
	// Only the tiled path drops triangles before preparing them.
	pairs := [][2]shade.Stats {
		{chunked.serial_stats, whole.serial_stats},
		{chunked.tiled_stats, whole.tiled_stats},
	}
	for pair in pairs {
		testing.expect_value(t, pair[0].source_chunks, u64(len(chunks)))
		testing.expect_value(t, pair[0].frustum_rejected_chunks, u64(0))
		testing.expect_value(t, pair[0].source_triangles, pair[1].source_triangles)
		testing.expect_value(t, pair[0].prepared_triangles, pair[1].prepared_triangles)
	}
}

@(test)
test_offscreen_chunks_are_culled_before_their_triangles :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	for &position in mesh.positions {
		position.x += 10000
	}
	chunks := meshes.make_chunks(&mesh, 32)
	defer delete(chunks)

	run := render_both(t, &mesh, chunks[:])
	defer run_destroy(&run)
	for stats in ([]shade.Stats{run.serial_stats, run.tiled_stats}) {
		testing.expect_value(t, stats.source_chunks, u64(len(chunks)))
		testing.expect_value(t, stats.frustum_rejected_chunks, u64(len(chunks)))
		testing.expect_value(t, stats.source_triangles, u64(0))
		testing.expect_value(t, stats.prepared_triangles, u64(0))
	}
	for pixel in run.serial.color {
		testing.expect_value(t, pixel, tiled.SCENE_CLEAR_COLOR)
	}
}

// Chunks that do not partition the mesh's triangles are refused.
@(test)
test_chunks_not_covering_the_mesh_are_rejected :: proc(t: ^testing.T) {
	mesh := load_sphere(t)
	defer meshes.destroy(&mesh)
	chunks := meshes.make_chunks(&mesh, 32)
	defer delete(chunks)
	white := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&white)
	fb, err := framebuffer.init(32, 32)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2))
	defer tiled.renderer_destroy(&renderer)
	textures := tiled.Pbr_Scene_Textures {
		slots = #partial {.Base_Color = &white},
	}

	partial := chunks[:len(chunks) - 1]
	testing.expect(
		t,
		!scene_diffuse(&fb, &mesh, &white, CAMERA, &shadow, &prepared, false, nil, partial),
		"serial accepts partial chunks",
	)
	for shadows_enabled in ([]bool{false, true}) {
		testing.expectf(
			t,
			!tiled.draw_mesh(
				&fb,
				{&mesh, textures, {}, partial},
				CAMERA,
				&renderer.state,
				{.Diffuse, shadows_enabled, true, 0, 0, nil},
			),
			"tiled accepts partial chunks, shadows %v",
			shadows_enabled,
		)
	}
}
