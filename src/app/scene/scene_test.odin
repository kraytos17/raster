package scene

import "core:slice"
import "core:testing"
import "src:app/cli"
import "src:asset"
import cameras "src:camera"
import "src:framebuffer"
import "src:tiled"

// Paths are relative to the repository root, where tests run.
@(private = "file")
TRIANGLE :: "assets/models/triangle.gltf"

@(private = "file")
options_for :: proc(path: string, variant := "") -> cli.Options {
	options, _ := cli.parse({})
	options.gltf_path = path
	options.variant_arg = variant
	return options
}

@(test)
test_variant_is_picked_by_index_or_name :: proc(t: ^testing.T) {
	Case :: struct {
		arg:    string,
		index:  int,
		result: Variant_Resolve,
	}
	names := []string{"Alpha", "Beta", "7"}
	cases := []Case {
		{"", -1, .Ok},
		{"0", 0, .Ok},
		{"2", 2, .Ok},
		{"Beta", 1, .Ok},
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
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)
}

@(test)
test_load_gltf_without_a_renderer :: proc(t: ^testing.T) {
	for path in ([]string{TRIANGLE, TEST_SHAPE}) {
		assets: Assets
		defer destroy(&assets)
		camera: cameras.Camera
		ok := load(options_for(path), &assets, nil, &camera)
		testing.expectf(t, ok, "%s loads", path)
		testing.expectf(t, len(assets.submeshes) == 1, "%s: one submesh", path)
		testing.expect(t, assets.has_environment, "environment lighting")
		testing.expect_value(t, assets.variant_index, -1)
		testing.expectf(t, camera.position != {}, "%s: camera framed", path)
	}
}

// Only a model that would vanish from behind gets back faces its file does not ask for.
@(test)
test_one_sided_models_get_back_faces :: proc(t: ^testing.T) {
	for path in ([]string{TRIANGLE, TEST_SHAPE}) {
		assets: Assets
		defer destroy(&assets)
		camera: cameras.Camera
		testing.expectf(t, load(options_for(path), &assets, nil, &camera), "%s loads", path)
		both := assets.submeshes[0].material.factors.double_sided
		testing.expectf(t, both == (path == TRIANGLE), "%s: both sides %v", path, both)
	}
}

// The caller frees what a failed load left behind, without leaks.
@(test)
test_load_failures_are_reported :: proc(t: ^testing.T) {
	Case :: struct {
		path, variant: string,
		error:         asset.Error,
	}
	cases := []Case {
		{"assets/models/no_such_model.glb", "", .FileNotFound},
		{TRIANGLE, "0", .UnsupportedGltf},
		{TRIANGLE, "Nope", .UnsupportedGltf},
	}
	for c in cases {
		assets: Assets
		defer destroy(&assets)
		camera: cameras.Camera
		ok := load(options_for(c.path, c.variant), &assets, nil, &camera)
		testing.expectf(t, !ok, "%s %q fails", c.path, c.variant)
		testing.expectf(t, assets.error == c.error, "%s: got %v", c.path, assets.error)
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
	camera: cameras.Camera
	testing.expect(t, load(options_for(""), &assets, &renderer, &camera), "loads")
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
	camera: cameras.Camera
	testing.expect(t, load(options_for(TEST_SHAPE), &assets, nil, &camera), "loads")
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

	scene := Scene {
		submeshes     = &assets.submeshes,
		white         = &assets.white,
		tile_renderer = &renderer,
		use_gltf      = true,
		variant_index = -1,
	}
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
