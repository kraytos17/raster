package scene

import "core:slice"
import "core:testing"
import "src:asset"
import "src:framebuffer"
import "src:tiled"

// Paths are relative to the repository root, where tests run.
@(private = "file")
TRIANGLE :: "assets/models/triangle.gltf"

@(test)
test_variant_is_picked_by_index_or_name :: proc(t: ^testing.T) {
	Case :: struct {
		arg:    string,
		index:  int,
		result: Variant_Error,
	}
	names := []string{"Alpha", "Beta", "7"}
	cases := []Case {
		{"", -1, .None},
		{"0", 0, .None},
		{"2", 2, .None},
		{"Beta", 1, .None},
		{"3", -1, .Index_Out_Of_Range},
		{"-1", -1, .Index_Out_Of_Range},
		// A number is an index even when a name matches it.
		{"7", -1, .Index_Out_Of_Range},
		{"beta", -1, .Unknown_Name},
		{"Nope", -1, .Unknown_Name},
	}
	for c in cases {
		index, result := resolve_variant(c.arg, names)
		testing.expectf(
			t,
			index == c.index && result == c.result,
			"%q: got %d, %v",
			c.arg,
			index,
			result,
		)
	}

	_, result := resolve_variant("0", nil)
	testing.expect_value(t, result, Variant_Error.Index_Out_Of_Range)
}

@(test)
test_load_gltf_without_a_renderer :: proc(t: ^testing.T) {
	for path in ([]string{TRIANGLE, TEST_SHAPE}) {
		assets: Assets
		defer destroy(&assets)
		err := load(path, "", false, &assets, nil)
		testing.expectf(t, err == nil, "%s loads: %v", path, err)
		testing.expectf(t, len(assets.submeshes) == 1, "%s: one submesh", path)
		testing.expect(t, assets.has_environment, "environment lighting")
		testing.expect_value(t, assets.variant_index, -1)
		testing.expect(t, assets.authored == nil, "%s: no authored camera", path)
	}
}

// Only a model that would vanish from behind gets back faces its file does not ask for.
@(test)
test_one_sided_models_get_back_faces :: proc(t: ^testing.T) {
	for path in ([]string{TRIANGLE, TEST_SHAPE}) {
		assets: Assets
		defer destroy(&assets)
		testing.expectf(t, load(path, "", false, &assets, nil) == nil, "%s loads", path)
		both := assets.submeshes[0].material.factors.double_sided
		testing.expectf(t, both == (path == TRIANGLE), "%s: both sides %v", path, both)
	}
}

// The caller frees what a failed load left behind, without leaks.
@(test)
test_load_failures_are_reported :: proc(t: ^testing.T) {
	Case :: struct {
		path, variant: string,
		error:         Load_Error,
	}
	cases := []Case {
		{"assets/models/no_such_model.glb", "", asset.Error.FileNotFound},
		{TRIANGLE, "0", Variant_Error.Index_Out_Of_Range},
		{TRIANGLE, "Nope", Variant_Error.Unknown_Name},
	}
	for c in cases {
		assets: Assets
		defer destroy(&assets)
		err := load(c.path, c.variant, false, &assets, nil)
		testing.expectf(t, err != nil, "%s %q fails", c.path, c.variant)
		testing.expectf(t, err == c.error, "%s: got %v", c.path, err)
	}
}

// The default scene, without a glTF path.
@(test)
test_load_the_default_scene :: proc(t: ^testing.T) {
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)
	assets: Assets
	defer destroy(&assets)
	testing.expect(t, load("", "", false, &assets, &renderer) == nil, "loads")
	testing.expect(t, len(assets.mesh.indices) > 0, "mesh")
	testing.expect(t, len(assets.tex.levels) > 0, "texture")
}

@(private = "file")
SIZE :: 96

// Draws the test shape and returns a copy of the displayed pixels.
@(private = "file")
draw_shape :: proc(t: ^testing.T, supersample, antialias: bool) -> []u32 {
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)
	assets: Assets
	defer destroy(&assets)
	testing.expect(t, load(TEST_SHAPE, "", false, &assets, nil) == nil, "loads")
	frame, err := framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	// Anti-aliasing points `color` at the renderer's buffer.
	owned := frame.color
	defer {
		frame.color = owned
		framebuffer.destroy(&frame)
	}
	samples: framebuffer.Framebuffer
	defer framebuffer.destroy(&samples)

	scene := scene_of(&assets, &renderer, false, nil)
	scene.environment = nil
	camera := camera_for_aspect(&scene, 1)
	failure := draw(&scene, &frame, &samples, camera, supersample, antialias)
	testing.expect_value(t, failure, Failure{})
	return slice.clone(frame.color, context.temp_allocator)
}

@(test)
test_draw_shows_the_model_smoothed_as_asked :: proc(t: ^testing.T) {
	plain := draw_shape(t, false, false)
	smoothed := draw_shape(t, false, true)
	sampled := draw_shape(t, true, false)
	both := draw_shape(t, true, true)

	center := SIZE / 2 * SIZE + SIZE / 2
	for image in ([][]u32{plain, smoothed, sampled}) {
		testing.expect(t, image[center] != image[0], "model against the background")
	}
	testing.expect(t, !slice.equal(plain, smoothed), "anti-aliasing changes edges")
	testing.expect(t, !slice.equal(plain, sampled), "supersampling changes edges")
	// Supersampled frames are smooth already.
	testing.expect(t, slice.equal(sampled, both), "no second smoothing")
}
