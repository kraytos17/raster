package content

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "src:app/scene"
import "src:catalogue"
import environments "src:environment"
import "src:gltf"
import "src:tiled"
import "src:vmath"

@(test)
test_model_name_is_the_file_name_without_extension :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"assets/models/Duck.glb", "Duck"},
		{"Duck.glb", "Duck"},
		{"/a.b/two.part.gltf", "two.part"},
		{"/a.b/plain", "plain"},
		{"dir/.hidden", ".hidden"},
		{scene.TEST_SHAPE, "Test sphere"},
	}
	for c in cases {
		testing.expect_value(t, model_name(c[0]), c[1])
	}
}

// Binary glTF files and folders holding a text one are offered, and the built-in
// shape after them. Loose text glTF files are not.
@(test)
test_model_list_ends_with_the_test_shape :: proc(t: ^testing.T) {
	models: [dynamic]string
	defer {
		for path in models {
			delete(path)
		}
		delete(models)
	}
	listing: catalogue.Catalogue
	list_models(&models, &listing)
	testing.expect(t, len(models) > 0, "never empty")
	testing.expect_value(t, models[len(models) - 1], scene.TEST_SHAPE)
	for path in models[:len(models) - 1] {
		name := model_name(path)
		suffix := fmt.tprintf("/%s/%s.gltf", name, name)
		testing.expectf(
			t,
			strings.has_suffix(path, ".glb") || strings.has_suffix(path, suffix),
			"%s",
			path,
		)
	}
}

@(test)
test_turning_the_sun_goes_round_and_keeps_other_lights :: proc(t: ^testing.T) {
	model: Model
	defer delete(model.lights)
	defer delete(model.assets.lights)
	append(
		&model.assets.lights,
		gltf.Light{kind = .Directional, color = {1, 1, 1}, intensity = 2, direction = {0, -1, -1}},
		gltf.Light{kind = .Point, color = {1, 0, 0}, intensity = 3, position = {1, 2, 3}},
	)
	append(&model.lights, ..model.assets.lights[:])
	home := sun(&model)

	// A quarter turn about the vertical.
	testing.expect(t, move_sun(&model, 90, 0), "turned")
	quarter := sun(&model)
	testing.expect(t, abs(quarter.y - home.y) < 1e-5, "height kept")
	testing.expectf(t, abs(vmath.dot(quarter, home) - home.y * home.y) < 1e-5, "%v", quarter)
	testing.expect_value(t, len(model.lights), 2)
	testing.expect_value(t, model.lights[1], model.assets.lights[1])

	move_sun(&model, -105, 0)
	move_sun(&model, 15, 0)
	testing.expect_value(t, len(model.lights), 2)
	testing.expect_value(t, model.lights[0], model.assets.lights[0])
}

// A panorama's sun stands in for the model's own.
@(test)
test_sky_sun_replaces_the_models :: proc(t: ^testing.T) {
	model: Model
	defer delete(model.lights)
	sky := vmath.normalize(vmath.Vec3{1, 1, 0})
	model.sky_sun = environments.Sun {
		toward   = sky,
		radiance = {3, 2, 1},
	}
	move_sun(&model, 0, 0)
	testing.expectf(t, vmath.length(sun(&model) - sky) < 1e-5, "got %v", sun(&model))
	light, _ := tiled.authored_sun(model.lights[:])
	testing.expect_value(t, light.color * light.intensity, vmath.Vec3{3, 2, 1})
}

@(test)
test_the_sun_rises_and_stays_above_the_horizon :: proc(t: ^testing.T) {
	model: Model
	defer delete(model.lights)
	height :: proc(model: ^Model) -> f32 {
		return math.to_degrees(math.asin(sun(model).y))
	}
	move_sun(&model, 90, 0)
	start, turned := height(&model), sun(&model)
	testing.expect(t, move_sun(&model, 0, 20), "raised")
	testing.expectf(t, abs(height(&model) - start - 20) < 0.01, "%v", height(&model))
	testing.expect(t, sun(&model).x > 0 && abs(sun(&model).z) < 1e-5, "still where it was turned")
	testing.expect(t, move_sun(&model, 0, -20), "lowered")
	testing.expectf(t, vmath.length(sun(&model) - turned) < 1e-5, "%v", sun(&model))

	steps := 0
	for move_sun(&model, 0, -SUN_STEP) {
		steps += 1
	}
	testing.expect(t, steps > 0 && height(&model) > 0, "stops above the horizon")
	for move_sun(&model, 0, SUN_STEP) {
	}
	testing.expect(t, height(&model) > 80 && height(&model) < 90, "stops below the zenith")
}

// N goes from the studio through every panorama and back to the studio.
@(test)
test_next_panorama_cycles_through_all_and_none :: proc(t: ^testing.T) {
	paths := []string{"a.hdr", "b.hdr"}
	steps := []struct {
		current, want: string,
		found:         bool,
	}{{"", "a.hdr", true}, {"a.hdr", "b.hdr", true}, {"b.hdr", "", false}}
	for step in steps {
		path, found := next_path(paths, step.current)
		testing.expect_value(t, path, step.want)
		testing.expect_value(t, found, step.found)
	}
	// A panorama dropped from elsewhere is followed by the first of the folder.
	path, _ := next_path(paths, "/tmp/dropped.hdr")
	testing.expect_value(t, path, "a.hdr")
}
