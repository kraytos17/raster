package main

// What the demo shows: the model list, the loaded model with its lights and
// floor, and how one frame of it is drawn.

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "src:assets/gltf"
import "src:memory"
import "src:presenter"
import "src:render"
import cam "src:render/camera"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"

@(private = "file")
MODEL_DIR :: "assets/models"
@(private = "file")
SCREENSHOT_DIR :: "screenshots"
@(private = "file")
DEBUG_BACKGROUND :: 0xFF0E1014
@(private = "file")
SUN_STEP :: math.TAU / 24

@(private)
View_Mode :: enum {
	Final,
	Clay,
	Albedo,
	Normals,
	Roughness_Metal,
	Wireframe,
	Depth,
}

@(private)
VIEW_NAMES := [View_Mode]string {
	.Final           = "final render",
	.Clay            = "clay: lighting only",
	.Albedo          = "albedo",
	.Normals         = "normals",
	.Roughness_Metal = "roughness (green) + metal (blue)",
	.Wireframe       = "wireframe",
	.Depth           = "depth",
}

@(private)
Demo_Model :: struct {
	assets:    App_Assets,
	lights:    [dynamic]gltf.Light, // the model's, or with the sun turned
	ground:    render.Ground,
	triangles: int,
	draws:     int,
	sun_steps: int,
}

// Every binary glTF in the model directory, the helmet first. The text ones
// there are test fixtures.
@(private)
list_models :: proc(models: ^[dynamic]string) {
	infos, err := os.read_all_directory_by_path(MODEL_DIR, context.temp_allocator)
	if err != nil {
		return
	}
	for info in infos {
		if strings.has_suffix(info.name, ".glb") {
			append(models, strings.concatenate({MODEL_DIR, "/", info.name}))
		}
	}
	slice.sort(models[:])
	for path, i in models {
		if strings.has_suffix(path, "/DamagedHelmet.glb") {
			for k := i; k > 0; k -= 1 {
				models[k] = models[k - 1]
			}
			models[0] = path
			break
		}
	}
}

@(private)
model_name :: proc(path: string) -> string {
	name := path
	if slash := strings.last_index_byte(name, '/'); slash >= 0 {
		name = name[slash + 1:]
	}
	if dot := strings.last_index_byte(name, '.'); dot > 0 {
		name = name[:dot]
	}
	return name
}

@(private)
demo_model_destroy :: proc(model: ^Demo_Model) {
	app_assets_destroy(&model.assets)
	delete(model.lights)
	render.ground_destroy(&model.ground)
	model^ = {}
}

// Loads `path` into an empty `model`. The renderer's shadow map follows the new
// model even on failure; the caller refreshes it for the one it keeps.
@(private)
demo_model_load :: proc(
	model: ^Demo_Model,
	options: Cli_Options,
	path: string,
	renderer: ^tiled.Tile_Renderer,
) -> bool {
	load_options := options
	load_options.gltf_path = path
	unused: cam.FREE_LOOK_CAMERA
	if !load_app_assets(load_options, &model.assets, renderer, &unused) {
		demo_model_destroy(model)
		return false
	}

	for &sub in model.assets.submeshes {
		// The floor goes under the pose that is drawn first.
		gltf.apply_animation(&sub, 0, 0)
		model.triangles += len(sub.mesh.indices) / 3
	}
	model.draws = len(model.assets.submeshes)
	model.ground = render.ground_init(model.assets.submeshes[:])
	append(&model.lights, ..model.assets.lights[:])
	return true
}

// Unit vector toward the sun.
@(private)
demo_sun :: proc(model: ^Demo_Model) -> vmath.Vec3 {
	if toward, _, found := tiled.authored_sun(model.lights[:]); found {
		return vmath.normalize(toward)
	}
	return vmath.normalize(vmath.Vec3{0, 3, 4})
}

@(private)
demo_update_shadows :: proc(model: ^Demo_Model, renderer: ^tiled.Tile_Renderer, soft: bool) {
	if !render.gltf_scene_shadows(renderer, &model.assets.submeshes, model.lights[:], soft) {
		fmt.eprintln("raster-odin: shadow map setup failed")
	}
}

// Turns the sun about the vertical by `steps` fifteen degree steps.
@(private)
demo_turn_sun :: proc(model: ^Demo_Model, steps: int) {
	model.sun_steps = (model.sun_steps + steps) %% 24
	clear(&model.lights)
	if model.sun_steps == 0 {
		append(&model.lights, ..model.assets.lights[:])
		return
	}

	toward, radiance, found := tiled.authored_sun(model.assets.lights[:])
	if found {
		toward = vmath.normalize(toward)
	} else {
		toward = vmath.normalize(vmath.Vec3{0, 3, 4})
		radiance = vmath.Vec3(floor.SCENE_SUN_SCALE)
	}
	s, c := math.sincos(f32(model.sun_steps) * SUN_STEP)
	turned := vmath.Vec3{toward.x * c + toward.z * s, toward.y, toward.z * c - toward.x * s}
	append(
		&model.lights,
		gltf.Light{kind = .Directional, direction = -turned, color = radiance, intensity = 1},
	)
	for light in model.assets.lights {
		if light.kind != .Directional {
			append(&model.lights, light)
		}
	}
}

// Draws the model and its scenery into `target`, which is display ready only for
// the debug views; the shaded views leave it in HDR for present_view.
@(private)
demo_draw_scene :: proc(
	d: ^Demo,
	target: ^memory.Framebuffer,
	camera: cam.FREE_LOOK_CAMERA,
) -> View_Failure {
	model := d.model
	settings := d.settings
	debug: tiled.Debug_View
	switch settings.view {
	case .Final, .Clay:
	case .Albedo:
		debug = .Albedo
	case .Normals:
		debug = .Normals
	case .Roughness_Metal:
		debug = .Roughness_Metal
	case .Wireframe:
		debug = .Wireframe
	case .Depth:
		debug = .Depth
	}

	environment := &model.assets.environment if model.assets.has_environment else nil
	if debug == .None {
		render.draw_backdrop(
			target,
			camera,
			d.tiles,
			{
				style = settings.backdrop,
				environment = environment,
				ground = &model.ground if settings.floor else nil,
				sun_toward = demo_sun(model),
			},
		)
	} else {
		slice.fill(target.color, DEBUG_BACKGROUND)
		slice.fill(target.depth, 0)
	}

	anim_count, ok := render.render_gltf_frame(
		target,
		{
			submeshes = &model.assets.submeshes,
			white = &model.assets.white,
			lights = model.lights[:],
			renderer = d.tiles,
			environment = environment if settings.environment else nil,
			soft_shadows = settings.soft_shadows,
			variant_index = model.assets.variant_index,
			anim_time = d.anim_time,
			anim_index = d.anim_index,
			keep_backdrop = true,
			clay = settings.view == .Clay,
			debug_view = debug,
		},
		camera,
	)
	d.anim_count = anim_count
	if !ok {
		return {what = "render failed"}
	}
	return {}
}

// Renders `width` x `height` into the demo's framebuffer and returns the display
// ready pixels in `frame.color`.
@(private)
demo_render :: proc(
	d: ^Demo,
	width, height: int,
	supersample: bool,
) -> (
	frame: memory.Framebuffer,
	failure: View_Failure,
) {
	frame = memory.framebuffer_view(&d.fb, width, height)
	camera := orbit_camera(d.orbit)
	target := &frame
	if supersample {
		if fit_err := memory.framebuffer_fit_samples(&d.samples, width, height); fit_err != .None {
			return frame, {"supersampling failed", fit_err}
		}
		target = &d.samples
	}
	failure = demo_draw_scene(d, target, camera)
	if failure.what != "" {
		return frame, failure
	}
	if d.settings.view == .Final || d.settings.view == .Clay {
		failure = present_view(
			d.tiles,
			&frame,
			&d.samples,
			supersample,
			d.settings.antialias,
		)
	} else if d.settings.antialias {
		// Already display pixels: only the edges need smoothing.
		pixels, ok := tiled.antialias_tiled(&frame, d.tiles)
		if !ok {
			return frame, {what = "anti-aliasing failed: out of memory"}
		}
		frame.color = pixels
	}
	return frame, failure
}

// Saves the current view at full size, supersampled, without the overlay.
@(private)
demo_screenshot :: proc(d: ^Demo) {
	shaded := d.settings.view == .Final || d.settings.view == .Clay
	supersample := shaded && d.fb.width * d.fb.height <= memory.SUPERSAMPLE_MAX_PIXELS
	frame, failure := demo_render(d, d.fb.width, d.fb.height, supersample)
	if failure.what != "" {
		report_failure(failure)
		return
	}
	png, ok := presenter.encode_fb_png(&frame, frame.width, frame.height)
	if !ok {
		demo_toast(d, "screenshot failed: could not encode")
		return
	}
	defer delete(png)

	if err := os.make_directory_all(SCREENSHOT_DIR); err != nil && err != .Exist {
		demo_toast(d, "screenshot failed: cannot create screenshots/")
		return
	}
	path := fmt.tprintf(
		"%s/%s-%d.png",
		SCREENSHOT_DIR,
		model_name(d.models[d.index]),
		time.time_to_unix_nano(time.now()) / 1_000_000,
	)
	if err := os.write_entire_file(path, png[:]); err != nil {
		demo_toast(d, "screenshot failed: cannot write")
		return
	}
	demo_toast(d, "saved %s", path)
	d.dirty = true
}
