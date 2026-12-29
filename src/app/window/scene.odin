package window

import "src:app/window/content"
import "src:app/window/prefs"
import "src:post"
// What the window shows: the model list, the loaded model with its lights and
// floor, and how one frame of it is drawn.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"
import "src:app/scene"
import "src:app/window/pacing"
import "src:backdrop"
import cameras "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:logs"
import "src:render"
import "src:texture"
import "src:tiled"

@(private = "file")
SCREENSHOT_DIR :: "screenshots"

// Behind the debug views, and wherever no picture is yet.
@(private)
BACKGROUND :: 0xFF0E1014

// How far a simplified mesh may stray on screen while the picture moves.
@(private = "file")
MOVING_LOD_PIXELS :: 0.5

// How much neighbouring pixels of a surface may differ, as a share of their
// brightness, for it to be shaded coarsely while the picture moves. Fine patterns
// on cloth start to smudge at 0.2.
@(private = "file")
MOVING_CONTRAST :: 0.1

// How much a surface may have changed since the last frame, as a share of its
// brightness, for its pixels to be reused while only the camera moves. More dulls fine
// detail.
@(private = "file")
REUSE_CONTRAST :: 0.1

@(private, rodata)
DEBUG_VIEWS := [prefs.View_Mode]tiled.Debug_View {
	.Final           = .None,
	.Clay            = .None,
	.Albedo          = .Albedo,
	.Normals         = .Normals,
	.Roughness_Metal = .Roughness_Metal,
	.Wireframe       = .Wireframe,
	.Depth           = .Depth,
}

// Whether a view is lit, tone mapped and worth refining.
@(private)
is_shaded :: proc(view: prefs.View_Mode) -> bool {
	return DEBUG_VIEWS[view] == .None
}

@(private)
update_shadows :: proc(model: ^content.Model, renderer: ^tiled.Renderer, soft: bool) {
	if !render.gltf_shadows(
		renderer,
		&model.assets.submeshes,
		model.lights[:],
		soft,
		model.assets.variant_index,
	) {
		logs.error(.Shadow, "the shadow map could not be drawn")
	}
}

// The surroundings that light the model, and the height they count as seen from.
@(private = "file")
view_environment :: proc(d: ^State) -> (environment: ^environments.Ibl, vantage: f32) {
	if panorama, lit := &d.content.panorama.?; lit {
		return &panorama.sky.environment, panorama.vantage
	}
	assets := &d.content.model.assets
	if assets.has_environment {
		environment = &assets.sky if d.settings.backdrop == .Sky else &assets.environment
	}
	return environment, 0
}

// What is drawn around and under the model.
@(private = "file")
view_scenery :: proc(d: ^State, environment: ^environments.Ibl, vantage: f32) -> backdrop.Scenery {
	model := d.content.model
	settings := d.settings
	sun_toward := content.sun(model)
	shade := backdrop.STUDIO_SHADE
	_, lit := d.content.panorama.?
	if light, found := tiled.authored_sun(model.lights[:]);
	   found && lit && .Environment in settings.toggles {
		shade = backdrop.sun_shade(light.color * light.intensity, sun_toward, environment)
	}
	return {
		style = settings.backdrop,
		environment = environment,
		ground = &model.ground if .Floor in settings.toggles else nil,
		sun_toward = sun_toward,
		shade = shade,
		vantage = vantage,
	}
}

// Everything needed to see a frame that could not be drawn again.
@(private = "file")
log_draw_failure :: proc(
	d: ^State,
	target: framebuffer.Framebuffer,
	camera: cameras.Camera,
	moving: bool,
) {
	panorama, _ := d.content.panorama.?
	logs.error(
		.Render,
		"%s could not be drawn at %dx%d: camera at %.4f %.4f %.4f, yaw %.4f, pitch %.4f, near %.4f, far %.4f, view %v, moving %v, animation %d at %.3f s, variant %d, material %q, panorama %q",
		content.model_name(d.content.paths[d.content.index]),
		target.width,
		target.height,
		camera.position.x,
		camera.position.y,
		camera.position.z,
		camera.yaw,
		camera.pitch,
		camera.near_plane,
		camera.far_plane,
		d.settings.view,
		moving,
		d.playback.clip,
		d.playback.time,
		d.content.model.assets.variant_index,
		d.content.surface.path,
		panorama.path,
	)
}

// Draws the model and its scenery into `target`, which is display ready only for
// the debug views; the shaded views leave it in HDR for present_view.
@(private)
draw_scene :: proc(
	d: ^State,
	target: ^framebuffer.Framebuffer,
	camera: cameras.Camera,
	moving := false,
	reuse := false,
	cache: ^backdrop.Cache = nil,
) -> scene.Failure {
	start := time.tick_now()
	model := d.content.model
	settings := d.settings
	debug := DEBUG_VIEWS[settings.view]

	// Rougher at a size chosen for speed.
	contrast: f32 = MOVING_CONTRAST
	if fixed, ok := d.scaler.fixed.?; ok {
		contrast /= fixed
	}

	environment, vantage := view_environment(d)
	scenery: backdrop.Scenery
	if debug == .None {
		scenery = view_scenery(d, environment, vantage)
	} else {
		slice.fill(target.color, BACKGROUND)
		slice.fill(target.depth, 0)
	}

	base_override: ^texture.Texture
	if picture, shown := &d.content.picture.?; shown {
		base_override = &picture.texture
	}

	timings: render.Frame_Timings
	anim_count, ok := render.gltf_frame(
		target,
		{
			submeshes = &model.assets.submeshes,
			white = &model.assets.white,
			lights = model.lights[:],
			renderer = d.tiles,
			environment = environment if .Environment in settings.toggles else nil,
			openness = &model.assets.openness,
			soft_shadows = .Soft_Shadows in settings.toggles,
			variant_index = model.assets.variant_index,
			anim_time = d.playback.time,
			anim_index = d.playback.clip,
			keep_backdrop = true,
			scenery = &scenery if debug == .None else nil,
			scenery_cache = cache,
			clay = settings.view == .Clay,
			base_override = base_override,
			material = d.content.surface.material,
			repeats = model.repeats,
			ao_radius = 0.06 * model.ground.radius if .Occlusion in settings.toggles else 0,
			debug_view = debug,
			lods = model.lods,
			lod_pixels = MOVING_LOD_PIXELS if moving && debug == .None else 0,
			coarse_contrast = contrast if moving else 0,
			reuse_contrast = REUSE_CONTRAST if reuse else 0,
		},
		camera,
		&timings,
	)

	pacing.add_stage(&d.stats, .Backdrop, timings.backdrop_ms, !d.frame.supersampled)
	pacing.add_stage(
		&d.stats,
		.Shadows,
		timings.anim_ms + timings.shadow_ms,
		!d.frame.supersampled,
	)
	pacing.add_stage(&d.stats, .Surfaces, timings.draw_ms, !d.frame.supersampled)
	pacing.add_stage(&d.stats, .Glass, timings.transmissive_ms, !d.frame.supersampled)
	d.playback.clips = anim_count
	if !ok {
		log_draw_failure(d, target^, camera, moving)
		return {.Render, .None}
	}

	logs.trace(
		.Render,
		"%dx%d drawn in %.2f ms: camera at %.3f %.3f %.3f, yaw %.3f, pitch %.3f",
		target.width,
		target.height,
		time.duration_milliseconds(time.tick_since(start)),
		camera.position.x,
		camera.position.y,
		camera.position.z,
		camera.yaw,
		camera.pitch,
	)
	return {}
}

// Renders `width` x `height` into the window's framebuffer and returns the display
// ready pixels in `frame.color`. `jitter` offsets the picture within its pixels.
@(private)
render_frame :: proc(
	d: ^State,
	width, height: int,
	supersample: bool,
	jitter: [2]f32,
	antialias: bool,
	moving := false, // may be drawn with simpler meshes and shading
	reuse := false, // may take pixels from the last frame, if that was drawn so too
	cache: ^backdrop.Cache = nil, // for the scenery of a view drawn more than once
) -> (
	frame: framebuffer.Framebuffer,
	failure: scene.Failure,
) {
	frame = framebuffer.view(&d.fb, width, height)
	camera := view_camera(d)
	camera.jitter = jitter
	target := &frame
	// Only the first picture of a model and screenshots need it: too large to keep.
	defer if supersample {
		framebuffer.destroy(&d.samples)
		d.samples = {}
	}
	if supersample {
		if fit_err := framebuffer.fit_samples(&d.samples, width, height); fit_err != .None {
			return frame, {.Supersample, fit_err}
		}
		target = &d.samples
	}

	failure = draw_scene(d, target, camera, moving, reuse, cache)
	if failure.step != .None || tiled.interrupted(d.tiles) {
		return frame, failure
	}

	start := time.tick_now()
	if is_shaded(d.settings.view) {
		bloom := .Bloom in d.settings.toggles
		failure = scene.present(d.tiles, &frame, &d.samples, supersample, antialias, bloom)
	} else if antialias {
		// Already display pixels: only the edges need smoothing.
		pixels, ok := post.antialias(&frame, &d.tiles.post, &d.tiles.state.executor)
		if !ok {
			return frame, {.Antialias, .None}
		}
		frame.color = pixels
	}

	pacing.record_stage(&d.stats, .Finish, &start, !d.frame.supersampled)
	return frame, failure
}

// Saves the current view at full size, supersampled, without the overlay.
@(private)
screenshot :: proc(d: ^State) {
	shaded := is_shaded(d.settings.view)
	supersample := shaded && d.fb.width * d.fb.height <= framebuffer.SUPERSAMPLE_MAX_PIXELS
	frame, failure := render_frame(
		d,
		d.fb.width,
		d.fb.height,
		supersample,
		{},
		.Antialias in d.settings.toggles,
	)
	if failure.step != .None {
		scene.report(failure)
		return
	}

	png, ok := framebuffer.encode_png(&frame, frame.width, frame.height)
	if !ok {
		logs.error(.App, "a screenshot of %dx%d cannot be encoded", frame.width, frame.height)
		toast(d, "screenshot failed: could not encode")
		return
	}

	defer delete(png)
	if err := os.make_directory_all(SCREENSHOT_DIR); err != nil && err != .Exist {
		logs.error(.App, "cannot create %q: %v", SCREENSHOT_DIR, err)
		toast(d, "screenshot failed: cannot create screenshots/")
		return
	}
	path := fmt.tprintf(
		"%s/%s-%d.png",
		SCREENSHOT_DIR,
		content.model_name(d.content.paths[d.content.index]),
		time.time_to_unix_nano(time.now()) / 1_000_000,
	)
	if err := os.write_entire_file(path, png[:]); err != nil {
		logs.error(.App, "cannot write %q: %v", path, err)
		toast(d, "screenshot failed: cannot write")
		return
	}

	logs.info(.App, "saved %q, %dx%d, %d KB", path, frame.width, frame.height, len(png) / 1024)
	toast(d, "saved %s", path)
}
