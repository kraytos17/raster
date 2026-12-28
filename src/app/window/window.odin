package window

// The window: an orbit viewer over every model, with a free camera, scenery,
// debug views and an on-screen overlay.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import "src:app/cli"
import "src:app/desktop"
import "src:app/scene"
import backdrops "src:backdrop"
import cameras "src:camera"
import "src:catalogue"
import environments "src:environment"
import "src:framebuffer"
import "src:logs"
import materials "src:material"
import "src:resolution"
import tx "src:texture"
import "src:tiled"
import "src:vmath"
import "vendor:sdl3"
import "vendor:sdl3/ttf"

// Time without the camera moved by hand before the model starts turning on its own.
@(private = "file")
TURNTABLE_DELAY_NS :: 5_000_000_000

@(private = "file")
TURNTABLE_RATE :: 0.28 // radians per second

// How long the turntable takes to reach that rate.
@(private = "file")
TURNTABLE_EASE_NS :: 1_500_000_000

// What M goes through: a frame rate to lower the render size for, or a size.
@(private)
Quality :: struct {
	name:     string,
	fps:      int, // 0 for the fixed `scale`
	coarsest: int, // level of resolution.SCALES it may go down to
	scale:    f32, // per side
}

// Any scaling visibly softens the picture, so by default a moving view gives up frame
// rate first.
@(private, rodata)
QUALITIES := [?]Quality {
	{name = "sharp, 30 fps", fps = 30, coarsest = resolution.SHARP_LEVEL},
	{name = "smooth, 60 fps", fps = 60, coarsest = len(resolution.SCALES) - 1},
	{name = "fastest, 120 fps", fps = 120, coarsest = len(resolution.SCALES) - 1},
	{name = "fixed 50%", scale = 0.5},
	{name = "fixed 35%", scale = 0.35},
	{name = "always full", scale = 1},
}

@(private)
set_quality :: proc(d: ^State, index: int) {
	d.quality = index
	quality := QUALITIES[index]
	if quality.fps > 0 {
		resolution.retarget(&d.scaler, quality.fps, quality.coarsest)
		logs.info(
			.Scaler,
			"quality %q: aims for %d fps, down to %.0f%% of each side",
			quality.name,
			quality.fps,
			100 * resolution.SCALES[quality.coarsest],
		)
	} else {
		resolution.reset(&d.scaler)
		d.scaler.fixed = quality.scale
		logs.info(.Scaler, "quality %q: fixed at %.0f%%", quality.name, 100 * quality.scale)
	}

	d.history = {}
	pulse_reset(&d.pulse)
}

// How much of the overlay is shown.
@(private)
Overlay :: enum {
	Full,
	Compact, // the frame rate alone
	Off,
}

// How long the refined picture takes to give way once the turntable moves.
@(private = "file")
FADE_OUT_NS :: 400_000_000

// How long the view has to rest before it is refined.
@(private = "file")
REST_DELAY_NS :: 80_000_000

// Images averaged into a resting view, one a frame, each offset within a pixel.
@(private)
REFINE_SAMPLES :: 16

// How many of them make a picture worth showing.
@(private = "file")
SHOW_SAMPLES :: 4

// How long the refined picture takes to appear over the moving one.
@(private = "file")
FADE_IN_NS :: 200_000_000

// How long the window has to keep its size before the model is framed for it, which
// takes a while for a large one.
@(private = "file")
REFRAME_DELAY_NS :: 150_000_000

// Moving pictures that take less than this are waited for.
@(private = "file")
WORTH_WAITING_MS :: 12

// Each new frame moves the averages of the stages by this much.
@(private = "file")
STAGE_BLEND :: 0.15

// How often a hidden window looks for events.
@(private = "file")
HIDDEN_WAIT_MS :: 100

@(private)
HISTORY_FRAMES :: 240

@(private)
Settings :: struct {
	view:         View_Mode,
	backdrop:     backdrops.Style,
	floor:        bool,
	soft_shadows: bool,
	environment:  bool, // image-based lighting
	occlusion:    bool, // ambient occlusion
	bloom:        bool,
	antialias:    bool,
	supersample:  bool,
	turntable:    bool,
	paused:       bool,
	overlay:      Overlay,
	help:         bool,
	log:          bool, // the latest messages are shown
}

// A field of State has the name of the package.
@(private = "file")
Panoramas :: catalogue.Panoramas

@(private)
State :: struct {
	window:          ^sdl3.Window,
	renderer:        ^sdl3.Renderer,
	texture:         ^sdl3.Texture,
	texture_size:    [2]int,
	relief:          Relief, // of the picture in `texture`
	painter:         Painter,
	refine:          framebuffer.Accumulator, // the resting view, for the painter
	refined:         ^sdl3.Texture, // its average, drawn over `texture`
	refined_size:    [2]int,
	refined_relief:  Relief,
	sample_next:     int, // of the resting view, to be asked for
	samples_shown:   int, // that the refined picture is made of
	epoch:           int, // counts the pictures asked for, for the samples of each
	unseen:          bool, // the camera moved and no picture was asked for since
	forget:          bool, // the painter's last picture is no use for the next one
	asked:           cameras.Camera, // of the last picture asked for
	motion:          Motion,
	refined_ns:      u64, // when the refined picture began to appear, 0 = not shown
	leaving_ns:      u64, // when it began to fade away again, 0 = it has not
	turning_ns:      u64, // when the turntable set off, 0 = it is not turning
	drawn_ns:        u64, // when the last moving frame was drawn, 0 = none just was
	fonts:           Fonts,
	tiles:           ^tiled.Renderer,
	options:         cli.Options,
	models:          [dynamic]string,
	catalogue:       catalogue.Catalogue,
	index:           int,
	model:           ^Model, // on the heap: the renderer points into it
	fb, samples:     framebuffer.Framebuffer,
	orbit:           Orbit,
	flying:          bool, // the free camera is in use, in place of the orbit
	free_camera:     cameras.Camera,
	looked:          bool, // the mouse turned the free camera since the last frame
	fly_velocity:    vmath.Vec3,
	fly_speed:       f32, // times the usual, set with the wheel
	resized_ns:      u64, // last time the window changed size
	settings:        Settings,
	scaler:          resolution.Scaler,
	quality:         int, // of QUALITIES
	stages:          [Stage]f32, // milliseconds each takes, on average
	frame_stages:    [Stage]f32, // and took in the last frame
	pulse:           Pulse,
	hud:             Hud_Cache,
	anim_time:       f32,
	anim_index:      int,
	anim_count:      int,
	running:         bool,
	dirty:           bool, // something other than the camera changed
	supersampled:    bool, // the frame on screen
	moving:          bool, // the frame on screen was drawn on the move
	frame_ms:        f32, // cost of the frame on screen
	history:         [HISTORY_FRAMES]f32,
	history_next:    int,
	now_ns:          u64,
	input_ns:        u64, // last time the camera was moved by hand, 0 = turn at once
	changed_ns:      u64, // last time the image moved
	loaded_ns:       u64,
	fresh:           bool, // the model has not been drawn yet
	toast:           [160]u8,
	toast_length:    int,
	toast_until:     u64,
	alert_seen:      int, // number of the last log record that needs no toast
	picker:          Picker,
	timeline:        Timeline,
	preferences:     Preferences, // as they were at the start
	wanted_model:    int, // index to load once the loader is free, or -1
	dropped:         bool, // wanted_model was added for this switch
	loader:          Loader,
	load_ns:         u64, // when it started
	wanted_image:    Request, // to load once the loader is free; none if no path
	picture:         tx.Texture, // shown on the model while has_picture
	has_picture:     bool,
	picture_path:    string, // owned
	sky:             Sky, // a panorama's light, used while has_sky
	has_sky:         bool,
	sky_path:        string, // owned
	exposure:        f32, // of the panorama
	former_backdrop: backdrops.Style, // to go back to without a panorama
	panoramas:       Panoramas,
	vantage:         f32, // height the panorama counts as taken from
	surface:         ^materials.Loaded, // drawn in place of the model's own, or nil
	surface_path:    string, // owned
	failed_surface:  string, // the last that did not load, for the next one to follow; owned
	image_path:      string, // the last picture that could be read either way; owned
	screenshot:      bool,
}

@(private)
toast :: proc(d: ^State, format: string, args: ..any) {
	text := fmt.bprintf(d.toast[:], format, ..args)
	d.toast_length = len(text)
	// Not now_ns: a load can have run since the loop read it.
	d.toast_until = sdl3.GetTicksNS() + 2_200_000_000
	logs.debug(.Window, "shown on screen: %s", text)
	// What was logged up to here led to this message, which says it better.
	d.alert_seen = logs.count()
}

// Shows the last warning or error of the log, unless a toast has told of it already.
@(private = "file")
show_alert :: proc(d: ^State) {
	buffer: [110]u8
	if number, text := logs.latest_alert(buffer[:]); number > d.alert_seen {
		// A text this long was most likely cut to fit.
		cut := "…" if len(text) >= len(buffer) - 3 else ""
		toast(d, "%s%s (J: log)", text, cut)
	}
}

// Starts loading what is wanted, once the loader is free: a model before the
// picture that is to go on it. The current one stays on screen, and usable,
// until it is ready.
@(private = "file")
start_wanted :: proc(d: ^State) {
	if d.loader.thread != nil || d.wanted_model < 0 && d.wanted_image.path == "" {
		return
	}

	// A toast about something else would hide what is happening.
	d.toast_length = 0
	if d.wanted_model >= 0 {
		request := Request{.Model, d.models[d.wanted_model], d.dropped, 0}
		loader_start(&d.loader, request, d.options)
		d.wanted_model, d.dropped = -1, false
	} else {
		loader_start(&d.loader, d.wanted_image, d.options)
		cancel_image(d)
	}

	d.load_ns = sdl3.GetTicksNS()
	logs.info(.Load, "loading %s %q", KIND_NAMES[d.loader.request.kind], d.loader.request.path)
}

@(private = "file", rodata)
KIND_NAMES := [Request_Kind]string {
	.Model    = "model",
	.Image    = "image",
	.Picture  = "picture",
	.Panorama = "panorama",
	.Material = "material",
}

// How long the load that just finished took.
@(private = "file")
load_ms :: proc(d: ^State) -> f64 {
	return f64(sdl3.GetTicksNS() - d.load_ns) * 1e-6
}

// Asks for an image, in place of any still waiting to be loaded.
@(private)
want_image :: proc(d: ^State, kind: Request_Kind, path: string, dropped: bool, exposure: f32) {
	owned := strings.clone(path)
	cancel_image(d)
	d.wanted_image = {kind, owned, dropped, exposure}
}

@(private)
cancel_image :: proc(d: ^State) {
	delete(d.wanted_image.path)
	d.wanted_image = {}
}

@(private)
remove_picture :: proc(d: ^State) {
	still(d)
	tx.destroy(&d.picture)
	delete(d.picture_path)
	d.picture_path = ""
	d.has_picture = false
	d.dirty = true
}

// move_sun, and a panorama with it. Its picture turns as a whole, but only its sun
// can rise: the horizon has to stay level. The sky and the light change with it.
@(private)
aim :: proc(d: ^State, turn, lift: int) -> bool {
	still(d)
	model := d.model
	move_sun(model, turn, lift) or_return
	if !d.has_sky {
		return true
	}

	environment := &d.sky.environment
	environment.turn = environments.turn_by(math.to_radians(f32(model.sun_turn)))
	shown: vmath.Vec3
	if model.sun_lift != 0 {
		shown = sun(model)
		shown.x, shown.z = environments.into_map(environment.turn, shown.x, shown.z)
	}
	if err := environments.set_daylight(environment, shown); err != .None {
		logs.warn(.Environment, "the light could not follow the sun: %v", err)
	} else if environment.daylight.height != 0 {
		// move_sun puts the sun first.
		model.lights[0].color *= environment.daylight.sun
	}

	logs.trace(.Input, "sun turned %d°, raised %d°", model.sun_turn, model.sun_lift)
	return true
}

// Puts the panorama's sun, or the model's own, over the model again.
@(private = "file")
relight :: proc(d: ^State) {
	d.model.sky_sun = sun_of_sky(&d.sky) if d.has_sky else nil
	aim(d, 0, 0)
	if d.model.draws > 0 {
		update_shadows(d.model, d.tiles, d.settings.soft_shadows)
	}
}

// Back to the lighting and backdrop there were before a panorama.
@(private)
remove_sky :: proc(d: ^State) {
	still(d)
	environments.destroy_ibl(&d.sky.environment)
	delete(d.sky_path)
	d.sky_path = ""
	d.has_sky = false
	d.settings.backdrop = d.former_backdrop
	d.model.sun_turn, d.model.sun_lift = 0, 0
	relight(d)
	d.dirty = true
}

// Takes what the loader finished.
@(private = "file")
adopt :: proc(d: ^State) -> bool {
	still(d)
	defer loader_release(&d.loader)
	switch d.loader.request.kind {
	case .Model:
		return adopt_model(d)
	case .Image, .Picture, .Panorama:
		return adopt_image(d)
	case .Material:
		return adopt_surface(d)
	}
	return false
}

@(private)
remove_surface :: proc(d: ^State) {
	still(d)
	if d.surface != nil {
		materials.destroy(d.surface)
		free(d.surface)
	}

	delete(d.surface_path)
	d.surface, d.surface_path = nil, ""
	d.dirty = true
}

@(private = "file")
adopt_surface :: proc(d: ^State) -> bool {
	path := d.loader.request.path
	if d.loader.surface == nil {
		delete(d.failed_surface)
		d.failed_surface = strings.clone(path)
		if d.loader.error == .FileNotFound {
			toast(d, "%s needs its textures: run just fetch-showcase", model_name(path))
		} else {
			toast(d, "could not load %s: %s", model_name(path), error_text(d.loader.error))
		}
		return false
	}

	remove_surface(d)
	d.surface, d.loader.surface = d.loader.surface, nil
	d.surface_path = strings.clone(path)
	add_tangents(d.model)
	logs.info(.Load, "material %q ready in %.0f ms", path, load_ms(d))
	toast(d, "material: %s", model_name(path))
	return true
}

@(private = "file")
adopt_image :: proc(d: ^State) -> bool {
	request := d.loader.request
	name := model_name(request.path)
	if d.loader.error != .None {
		reason := error_text(d.loader.error)
		if d.loader.error == .MalformedImage {
			reason = "the picture is damaged"
		}

		toast(d, "could not load %s: %s", name, reason)
		return false
	}

	lower := strings.to_lower(request.path, context.temp_allocator)
	if !strings.has_suffix(lower, ".hdr") {
		path := strings.clone(request.path)
		delete(d.image_path)
		d.image_path = path
	}
	if !d.loader.image.is_sky {
		// Read the other way, it is no longer the panorama.
		if d.has_sky && d.sky_path == request.path {
			remove_sky(d)
		}

		remove_picture(d)
		d.picture, d.loader.image.picture = d.loader.image.picture, {}
		d.picture_path = strings.clone(request.path)
		d.has_picture = true
		logs.info(.Load, "picture %q ready in %.0f ms", request.path, load_ms(d))
		toast(d, "picture applied, Backspace to restore")
	} else {
		// A reload at another exposure is moot once the panorama is gone.
		if !request.dropped && !(d.has_sky && d.sky_path == request.path) {
			logs.debug(.Load, "%s is no longer wanted, thrown away", name)
			return false
		}
		if d.has_picture && d.picture_path == request.path {
			remove_picture(d)
		}
		if !d.has_sky {
			d.former_backdrop = d.settings.backdrop
		}

		path := strings.clone(request.path)
		delete(d.sky_path)
		d.sky_path = path
		environments.destroy_ibl(&d.sky.environment)
		d.sky, d.loader.image.sky = d.loader.image.sky, {}
		d.has_sky = true
		d.exposure = request.exposure
		sun_text := "no sun"
		if d.sky.has_sun {
			height := math.to_degrees(math.asin(clamp(d.sky.sun.toward.y, -1, 1)))
			sun_text = fmt.tprintf("sun %.0f° high", height)
		}

		logs.info(
			.Load,
			"panorama %q ready in %.0f ms, exposure %.2f, %s",
			request.path,
			load_ms(d),
			d.exposure,
			sun_text,
		)
		if request.dropped {
			d.settings.backdrop = .Sky
			d.model.sun_turn, d.model.sun_lift = 0, 0
			listed, _ := catalogue.find_panorama(&d.panoramas, name)
			d.vantage = listed.height
			if listed.note != "" {
				toast(d, "%s", listed.note)
			} else {
				toast(d, "panorama applied, - and = set exposure, Backspace to restore")
			}
		} else {
			toast(d, "exposure %.2f", d.exposure)
		}
		relight(d)
	}

	d.dirty = true
	return true
}

// The new model replaces the current one, which stays on failure.
@(private = "file")
adopt_model :: proc(d: ^State) -> bool {
	request := d.loader.request
	index, found := slice.linear_search(d.models[:], request.path)
	assert(found)
	if d.loader.result == nil {
		reason := error_text(d.loader.error)
		toast(d, "could not load %s: %s", model_name(request.path), reason)
		// A dropped file that turns out not to load leaves the list again.
		if request.dropped && d.wanted_model != index {
			delete(d.models[index])
			ordered_remove(&d.models, index)
			d.index -= int(d.index > index)
			d.wanted_model -= int(d.wanted_model > index)
		}
		return false
	}
	// Something else was asked for meanwhile.
	if d.wanted_model >= 0 && d.wanted_model != index {
		logs.debug(.Load, "%s is no longer wanted, thrown away", model_name(request.path))
		return false
	}

	d.wanted_model, d.dropped = -1, false
	model_destroy(d.model)
	free(d.model)

	d.model, d.loader.result = d.loader.result, nil
	d.index = index
	set_flying(d, false)
	remove_picture(d)
	if d.surface != nil {
		add_tangents(d.model)
	}

	d.model.sky_sun = sun_of_sky(&d.sky) if d.has_sky else nil
	aim(d, 0, 0)
	aspect := f32(d.fb.width) / f32(d.fb.height)
	ground := &d.model.ground
	view := catalogue.DEFAULT_VIEW
	if entry, listed := catalogue.find(&d.catalogue, model_name(d.models[index])); listed {
		view = entry.view
	}

	d.orbit = orbit_init(d.model.assets.submeshes[:], ground.center, ground.radius, aspect, view)
	title := fmt.ctprintf("raster-odin — %s", model_name(d.models[index]))
	sdl3.SetWindowTitle(d.window, title)
	d.anim_time, d.anim_index, d.anim_count = 0, 0, d.model.clips
	// A new model plays, as it was made to.
	d.settings.paused, d.timeline = false, {}
	d.toast_length = 0

	// Until then the old one stays where it is.
	d.relief.columns, d.refined_relief.columns = 0, 0
	// The new model starts at full size, and fades in once it is drawn.
	resolution.reset(&d.scaler)
	pulse_reset(&d.pulse)
	d.loaded_ns = 0
	d.fresh = true
	// The variant argument names a variant of the first model only.
	d.options.variant_arg = ""
	if d.model.draws > 0 {
		update_shadows(d.model, d.tiles, d.settings.soft_shadows)
	}

	logs.info(
		.Load,
		"%s loaded in %.0f ms: %d triangles in %d meshes, %d animations, %d variants, radius %.3f",
		model_name(request.path),
		load_ms(d),
		d.model.triangles,
		d.model.draws,
		d.model.clips,
		len(d.model.assets.variant_names),
		d.model.ground.radius,
	)

	d.input_ns = sdl3.GetTicksNS()
	d.dirty = true
	return true
}

// Loads the first model that works, starting at d.index.
@(private = "file")
load_first :: proc(d: ^State) -> bool {
	first := d.index
	for offset in 0 ..< len(d.models) {
		d.wanted_model = (first + offset) % len(d.models)
		start_wanted(d)
		// Say what is happening: loading can take a moment.
		present(d)
		loader_wait(&d.loader)
		if adopt(d) {
			return true
		}
		// An explicit request that fails is an error, not a cue to show another.
		if d.options.gltf_path != "" {
			break
		}
	}
	return false
}

// Puts the rendered pixels into a texture of their size, for present to show.
// `texture` is made or remade when `size` is not theirs.
@(private = "file")
upload :: proc(d: ^State, texture: ^^sdl3.Texture, size: ^[2]int, drawn: ^Drawn) -> scene.Failure {
	width, height := drawn.shot.width, drawn.shot.height
	if size^ != {width, height} {
		sdl3.DestroyTexture(texture^)
		texture^ = sdl3.CreateTexture(d.renderer, .ARGB8888, .STREAMING, i32(width), i32(height))
		if texture^ == nil {
			logs.error(.Sdl, "no texture of %dx%d: %s", width, height, sdl3.GetError())
			return {what = "texture creation failed"}
		}

		sdl3.SetTextureScaleMode(texture^, .LINEAR)
		sdl3.SetTextureBlendMode(texture^, sdl3.BLENDMODE_BLEND)
		size^ = {width, height}
		logs.debug(.Window, "picture is %dx%d now", width, height)
	}

	start := time.tick_now()
	if !sdl3.UpdateTexture(texture^, nil, raw_data(drawn.pixels), i32(width * 4)) {
		logs.error(.Sdl, "cannot fill a texture of %dx%d: %s", width, height, sdl3.GetError())
	}

	drawn.stages[.Upload] = f32(time.duration_milliseconds(time.tick_since(start)))
	drawn.ms += drawn.stages[.Upload]
	d.frame_stages = drawn.stages
	if !drawn.shot.supersample {
		for ms, stage in drawn.stages {
			d.stages[stage] += (ms - d.stages[stage]) * STAGE_BLEND
		}
	}
	return {}
}

// Whether less than full quality was asked for, moving or not.
@(private = "file")
is_reduced :: proc(d: ^State) -> bool {
	return d.scaler.fixed != 0 && d.scaler.fixed < 1
}

@(private = "file")
samples_wanted :: proc(settings: Settings) -> int {
	return REFINE_SAMPLES if settings.supersample else 1
}

// How the camera has been moving lately.
@(private)
Motion :: struct {
	camera:   cameras.Camera, // at the last look
	ns:       u64, // when that was, 0 = not since something else changed
	velocity: vmath.Vec3, // a second
	turn:     [2]f32, // yaw and pitch, in radians a second
}

// How fast the motion counts as what it was lately, in seconds: a mouse moves unevenly.
@(private = "file")
MOTION_MEMORY :: 0.04

// The most a picture is drawn ahead, in seconds, and in radians of turn.
@(private = "file")
MAX_AHEAD :: 0.15

@(private = "file")
MAX_AHEAD_TURN :: 0.4

@(private)
motion_follow :: proc(motion: ^Motion, camera: cameras.Camera, now_ns: u64) {
	dt := f32(f64(now_ns - min(motion.ns, now_ns)) * 1e-9)
	if motion.ns == 0 || dt > 0.25 {
		motion^ = {
			camera = camera,
			ns     = now_ns,
		}
		return
	}
	if dt < 1e-3 {
		return
	}

	share := 1 - math.exp(-dt / MOTION_MEMORY)
	velocity := (camera.position - motion.camera.position) / dt
	turn := [2]f32{camera.yaw - motion.camera.yaw, camera.pitch - motion.camera.pitch} / dt
	motion.velocity += (velocity - motion.velocity) * share
	motion.turn += (turn - motion.turn) * share
	motion.camera, motion.ns = camera, now_ns
}

// Where the camera will be in `wanted` seconds if it goes on like this.
@(private)
motion_ahead :: proc(motion: ^Motion, camera: cameras.Camera, wanted: f32) -> cameras.Camera {
	ahead := camera
	seconds := min(wanted, MAX_AHEAD)
	turn := motion.turn * seconds
	most := max(abs(turn.x), abs(turn.y))
	if most > MAX_AHEAD_TURN {
		seconds *= MAX_AHEAD_TURN / most
		turn *= MAX_AHEAD_TURN / most
	}

	ahead.position += motion.velocity * seconds
	ahead.yaw += turn.x
	ahead.pitch += turn.y
	return ahead
}

// Asks for one more image of the resting view's average, if it still wants any.
@(private = "file")
refine :: proc(d: ^State) {
	target := samples_wanted(d.settings)
	if d.sample_next >= target || painter_has_next(&d.painter) {
		return
	}

	shot := shot_of(d, .Sample)
	shot.width, shot.height = resolution.extent(&d.scaler, d.fb.width, d.fb.height, true)
	shot.sample = d.sample_next
	// The filter is only for a lone image.
	shot.antialias &&= target == 1
	shot.simpler = is_reduced(d)
	shot.changed = d.forget
	d.forget = false
	d.sample_next += 1
	painter_ask(&d.painter, shot)
}

// Takes one more image of the resting view, and shows them once there are enough.
@(private = "file")
show_sample :: proc(d: ^State, drawn: ^Drawn) -> scene.Failure {
	shot := &drawn.shot
	if shot.epoch != d.epoch {
		return {} // of a view that is gone
	}

	resolution.estimate(&d.scaler, f64(drawn.ms))
	if shot.sample + 1 < min(SHOW_SAMPLES, samples_wanted(shot.settings)) {
		return {}
	}
	if failure := upload(d, &d.refined, &d.refined_size, drawn); failure.what != "" {
		return failure
	}

	d.refined_relief, drawn.relief = drawn.relief, d.refined_relief
	d.samples_shown = shot.sample + 1
	if d.refined_ns == 0 || d.leaving_ns != 0 {
		d.refined_ns, d.leaving_ns = sdl3.GetTicksNS(), 0
	}
	return {}
}

// Puts a finished picture on screen.
@(private = "file")
show :: proc(d: ^State, drawn: ^Drawn) -> scene.Failure {
	if drawn.failure.what != "" {
		return drawn.failure
	}
	if drawn.shot.kind == .Sample {
		return show_sample(d, drawn)
	}
	if failure := upload(d, &d.texture, &d.texture_size, drawn); failure.what != "" {
		return failure
	}

	d.relief, drawn.relief = drawn.relief, d.relief
	d.anim_count = drawn.anim_count
	shot := &drawn.shot
	// The picture changed: what was refined is stale. The turntable starts so
	// slowly that it can fade away instead of vanishing.
	if !shot.turning || shot.changed {
		d.refined_ns, d.leaving_ns = 0, 0
	} else if d.refined_ns != 0 && d.leaving_ns == 0 {
		d.leaving_ns = sdl3.GetTicksNS()
	}

	now := sdl3.GetTicksNS()
	d.frame_ms = drawn.ms
	resting := shot.kind == .Resting
	shaded := is_shaded(shot.settings.view)
	if !resting {
		// A frame that others will reuse, but had none to reuse itself, costs more than
		// they will. One asked for before the size changed says nothing about the new one.
		width, height := resolution.extent(&d.scaler, d.fb.width, d.fb.height, !shaded)
		if shaded && !drawn.first && width == shot.width && height == shot.height {
			resolution.record(&d.scaler, f64(drawn.ms))
		}
		// The graph shows the rate of new pictures, waiting for the display included,
		// not just what drawing costs.
		if d.drawn_ns != 0 {
			ms := f32(f64(now - d.drawn_ns) * 1e-6)
			d.history[d.history_next] = ms
			d.history_next = (d.history_next + 1) % HISTORY_FRAMES
			pulse_frame(d, ms)
		}
	} else if shaded && !shot.supersample {
		resolution.estimate(&d.scaler, f64(drawn.ms))
	}

	d.drawn_ns = 0 if resting else now
	d.supersampled = shot.supersample
	d.moving = !resting
	if shot.fresh {
		d.loaded_ns = now
		d.changed_ns = 0
	}
	return {}
}

// Draws an animated model unseen until the render size it can keep up is found,
// so that it does not visibly coarsen once it is on screen.
@(private = "file")
settle :: proc(d: ^State) -> scene.Failure {
	still(d)
	drawn := &d.painter.spare
	// Enough decisions to get from the largest size to the smallest.
	for _ in 0 ..< 3 * resolution.WINDOW {
		drawn.shot = shot_of(d, .Moving)
		shot := &drawn.shot
		shot.width, shot.height = resolution.extent(&d.scaler, d.fb.width, d.fb.height, false)
		shot.simpler = true
		draw_shot(&d.painter.canvas, drawn)
		if drawn.failure.what == "" {
			// Timed like a shown frame, upload included.
			drawn.failure = upload(d, &d.texture, &d.texture_size, drawn)
		}
		if drawn.failure.what != "" {
			return drawn.failure
		}

		resolution.record(&d.scaler, f64(drawn.ms))
		d.anim_time += 1.0 / resolution.MAX_FPS
	}

	d.anim_time = 0
	return {}
}

// Shows what was finished, and asks for a new picture if anything it shows has changed.
@(private = "file")
update_frame :: proc(d: ^State, moving: bool) -> scene.Failure {
	if drawn, ok := painter_take(&d.painter); ok {
		if failure := show(d, drawn); failure.what != "" {
			return failure
		}
	}

	animating := d.anim_count > 0 && !d.settings.paused
	if moving || animating {
		d.changed_ns = d.now_ns
	}

	d.unseen ||= moving
	camera := view_camera(d)
	if d.dirty || d.fresh {
		d.motion = {}
	}

	motion_follow(&d.motion, camera, d.now_ns)
	// The last picture of a movement was drawn for a place the camera did not get to.
	if !moving && !same_view(d.asked, camera) {
		d.unseen = true
	}

	shaded := is_shaded(d.settings.view)
	if d.fresh && animating && shaded && d.scaler.fixed == 0 {
		if failure := settle(d); failure.what != "" {
			return failure
		}
	}

	// The first picture of a still model is made at once, not after a rest.
	resting := !animating && (d.fresh || !moving && d.now_ns - d.changed_ns >= REST_DELAY_NS)
	if !d.dirty && !d.unseen && !animating && !d.fresh {
		if resting {
			d.drawn_ns = 0
			if shaded {
				refine(d)
			}
		}
		return {}
	}

	d.epoch += 1
	d.sample_next = 0
	shot := shot_of(d, .Resting if resting else .Moving)
	// The debug views are cheap enough to draw at full size all the time.
	full := resting || !shaded
	shot.width, shot.height = resolution.extent(&d.scaler, d.fb.width, d.fb.height, full)
	// Only behind a load: it takes several times an ordinary frame.
	shot.supersample =
		d.fresh &&
		resting &&
		shaded &&
		!is_reduced(d) &&
		d.settings.supersample &&
		shot.width * shot.height <= framebuffer.SUPERSAMPLE_MAX_PIXELS

	shot.simpler = !resting || is_reduced(d)
	// Not where every pixel was asked for, nor across a change of anything but the view.
	shot.reuse = !resting && shaded && d.scaler.fixed != 1
	shot.changed = d.dirty || d.fresh || d.forget
	shot.fresh = d.fresh
	shot.turning = d.turning_ns != 0 && !animating
	if moving && d.painter.thread != nil && d.frame_ms >= WORTH_WAITING_MS {
		// It is on screen from when it is done until the next one is.
		shot.camera = motion_ahead(&d.motion, camera, 1.5 * d.frame_ms / 1000)
	}

	d.asked = shot.camera
	d.dirty, d.fresh, d.unseen, d.forget = false, false, false, false
	painter_ask(&d.painter, shot)
	// A picture that takes less than a round is worth waiting for: it is exact.
	if !resting && d.frame_ms < WORTH_WAITING_MS {
		patience := time.Duration(WORTH_WAITING_MS * f32(time.Millisecond))
		if drawn, ok := painter_take(&d.painter, patience); ok {
			return show(d, drawn)
		}
	}
	return {}
}

@(private = "file")
present :: proc(d: ^State) {
	sdl3.SetRenderDrawColor(d.renderer, 0x0E, 0x10, 0x14, 0xFF)
	sdl3.RenderClear(d.renderer)
	camera := view_camera(d)
	size := [2]f32{f32(d.fb.width), f32(d.fb.height)}
	if d.texture != nil {
		draw_shifted(d.renderer, d.texture, &d.relief, camera, size, 1)
	}
	if d.refined_ns != 0 {
		now := sdl3.GetTicksNS()
		shown := min(f64(now - d.refined_ns) / FADE_IN_NS, 1)
		if d.leaving_ns != 0 {
			shown *= max(1 - f64(now - d.leaving_ns) / FADE_OUT_NS, 0)
			if shown == 0 {
				d.refined_ns, d.leaving_ns = 0, 0
			}
		}
		draw_shifted(d.renderer, d.refined, &d.refined_relief, camera, size, f32(shown))
	}

	draw_overlay(d)
	sdl3.RenderPresent(d.renderer)
}

// The camera the frame is drawn from.
@(private)
view_camera :: proc(d: ^State) -> cameras.Camera {
	if !d.flying {
		return orbit_camera(d.orbit)
	}

	camera := d.free_camera
	fly_planes(&camera, d.model.ground.center, d.model.ground.radius)
	return camera
}

// Takes off from where the orbit camera is, or returns to it. The mouse is
// captured while flying, so that it can turn without end.
@(private)
set_flying :: proc(d: ^State, flying: bool) {
	if d.flying == flying {
		return
	}

	d.flying = flying
	d.looked, d.fly_velocity = false, {}
	if flying {
		d.free_camera = orbit_camera(d.orbit)
	}

	capture_mouse(d, flying)
	eye := view_camera(d).position
	logs.debug(.Input, "free camera %v at %.3f %.3f %.3f", flying, eye.x, eye.y, eye.z)
	if !flying {
		// Back to another place; taking off starts from the same one.
		d.dirty = true
		hold_turntable(d)
	}
}

// Hides the pointer and reads only how the mouse moves.
@(private)
capture_mouse :: proc(d: ^State, captured: bool) {
	if !sdl3.SetWindowRelativeMouseMode(d.window, captured) && captured {
		logs.warn(
			.Input,
			"the mouse cannot be captured, looking around stops at the window's edge: %s",
			sdl3.GetError(),
		)
	}
}

// Moves the free camera by the keys held; true if it moved or turned.
@(private = "file")
fly_step :: proc(d: ^State, dt: f32) -> bool {
	held := sdl3.GetKeyboardState(nil)
	keys: bit_set[Fly_Key]
	bindings := [Fly_Key]sdl3.Scancode {
		.Forward = .W,
		.Back    = .S,
		.Left    = .A,
		.Right   = .D,
		.Down    = .Q,
		.Up      = .E,
	}
	for scancode, key in bindings {
		// They type in the list while it is open.
		if held[int(scancode)] && !d.picker.open {
			keys += {key}
		}
	}

	// The speed follows the size of the scene, so that it feels the same in any.
	speed := d.model.ground.radius * d.fly_speed
	if held[int(sdl3.Scancode.LSHIFT)] || held[int(sdl3.Scancode.RSHIFT)] {
		speed *= FLY_BOOST
	}

	moved := fly_move(&d.free_camera, &d.fly_velocity, keys, speed, dt) || d.looked
	d.looked = false
	if moved {
		hold_turntable(d)
	}
	return moved
}

// Whether the model turns on its own now, unless a mouse button is held.
@(private)
turntable_due :: proc(d: ^State) -> bool {
	if d.flying || d.orbit.inside || !d.settings.turntable {
		return false
	}
	return d.input_ns == 0 || d.now_ns - min(d.now_ns, d.input_ns) > TURNTABLE_DELAY_NS
}

// Whether nobody can see the window: minimized, on another desktop or covered.
@(private)
is_hidden :: proc(flags: sdl3.WindowFlags) -> bool {
	return flags & {.HIDDEN, .MINIMIZED, .OCCLUDED} != {}
}

// Sends SDL's own messages to the log. Those about its normal work are only made if the
// log wants them.
@(private = "file")
log_sdl :: proc() {
	least := sdl3.LogPriority.WARN
	if logs.wanted(.Trace, .Sdl) {
		least = .VERBOSE
	} else if logs.wanted(.Debug, .Sdl) {
		least = .DEBUG
	}

	sdl3.SetLogPriorities(least)
	sdl3.SetLogOutputFunction(take_sdl_message, nil)
}

@(private = "file")
take_sdl_message :: proc "c" (
	_: rawptr,
	_: sdl3.LogCategory,
	priority: sdl3.LogPriority,
	message: cstring,
) {
	context = runtime.default_context()
	switch priority {
	case .INVALID, .TRACE, .VERBOSE:
		logs.trace(.Sdl, "%s", message)
	case .DEBUG:
		logs.debug(.Sdl, "%s", message)
	case .INFO:
		logs.info(.Sdl, "%s", message)
	case .WARN:
		logs.warn(.Sdl, "%s", message)
	case .ERROR, .CRITICAL:
		logs.error(.Sdl, "%s", message)
	}
}

// What the window got from the desktop.
@(private = "file")
log_window :: proc(d: ^State, late_at_once: bool) {
	width, height: i32
	sdl3.GetWindowSizeInPixels(d.window, &width, &height)
	display: sdl3.DisplayMode
	if mode := sdl3.GetCurrentDisplayMode(sdl3.GetDisplayForWindow(d.window)); mode != nil {
		display = mode^
	}
	logs.info(
		.Window,
		"window %dx%d pixels at scale %.2f, %s video, %s renderer, display %dx%d at %.0f Hz, late frames shown at once: %v",
		width,
		height,
		sdl3.GetWindowDisplayScale(d.window),
		sdl3.GetCurrentVideoDriver(),
		sdl3.GetRendererName(d.renderer),
		display.w,
		display.h,
		display.refresh_rate,
		late_at_once,
	)
}

// The window. False, with the reason printed, when it could not start or
// stopped because of a failure.
run :: proc(options: cli.Options, tiles: ^tiled.Renderer) -> bool {
	d := new(State)
	d^ = {
		model        = new(Model),
		tiles        = tiles,
		options      = options,
		running      = true,
		wanted_model = -1,
	}
	defer {
		loader_destroy(&d.loader)
		cancel_image(d)
		tx.destroy(&d.picture)
		environments.destroy_ibl(&d.sky.environment)

		delete(d.picture_path)
		delete(d.sky_path)
		delete(d.image_path)
		model_destroy(d.model)
		free(d.model)
		for path in d.models {
			delete(path)
		}

		delete(d.models)
		catalogue.destroy(&d.catalogue)
		catalogue.destroy_panoramas(&d.panoramas)
		remove_surface(d)
		delete(d.failed_surface)
		picker_destroy(&d.picker)
		framebuffer.destroy(&d.fb)
		framebuffer.destroy(&d.samples)
		framebuffer.accumulator_destroy(&d.refine)
		relief_destroy(&d.relief)
		relief_destroy(&d.refined_relief)
		free(d)
	}

	// Not the temporary string: that is freed with every frame.
	kept := "" if options.frame_limit > 0 else strings.clone(preferences_path())
	defer delete(kept)
	preferences_apply(d, preferences_load(kept) if kept != "" else DEFAULT_PREFERENCES)
	size := [2]int{options.width, options.height}
	flags := sdl3.WindowFlags{.RESIZABLE, .HIGH_PIXEL_DENSITY}
	if !options.size_given {
		if d.preferences.size != {} {
			size = d.preferences.size
		}
		if d.preferences.maximized {
			flags += {.MAXIMIZED}
		}
	}

	d.catalogue, _ = catalogue.load()
	list_models(&d.models, &d.catalogue)
	if options.gltf_path != "" {
		found := false
		for path, i in d.models {
			if path == options.gltf_path {
				d.index, found = i, true
			}
		}
		if !found {
			d.index = len(d.models)
			append(&d.models, fmt.aprint(options.gltf_path))
		}
	}

	desktop.prepare()
	log_sdl()
	if !sdl3.Init({.VIDEO}) {
		logs.error(.Sdl, "SDL did not start: %s", sdl3.GetError())
		return false
	}

	defer sdl3.Quit()
	if !sdl3.CreateWindowAndRenderer(
		"raster-odin",
		i32(size.x),
		i32(size.y),
		flags,
		&d.window,
		&d.renderer,
	) {
		logs.error(.Sdl, "no window: %s", sdl3.GetError())
		return false
	}
	defer sdl3.DestroyWindow(d.window)
	defer sdl3.DestroyRenderer(d.renderer)
	defer sdl3.DestroyTexture(d.texture)
	defer sdl3.DestroyTexture(d.refined)
	defer sdl3.DestroyTexture(d.hud.texture)

	desktop.set_icon(d.window)
	sdl3.SetWindowMinimumSize(d.window, desktop.MIN_WIDTH, desktop.MIN_HEIGHT)
	if !ttf.Init() {
		logs.error(.Sdl, "no fonts: %s", sdl3.GetError())
		return false
	}

	defer ttf.Quit()
	defer fonts_destroy(&d.fonts)
	if !fonts_init(&d.fonts, d.renderer) {
		logs.error(.Sdl, "the overlay's fonts did not open: %s", sdl3.GetError())
		return false
	}

	// Paces the loop while nothing needs rendering. Where the display allows it, a late
	// frame is shown at once: waiting for the next refresh would turn 50 fps into 30.
	adaptive := sdl3.SetRenderVSync(d.renderer, sdl3.RENDERER_VSYNC_ADAPTIVE)
	if !adaptive {
		sdl3.SetRenderVSync(d.renderer, 1)
	}

	log_window(d, adaptive)
	fb, fb_err := framebuffer.init_ex(size.x, size.y, true)
	if fb_err != .None {
		logs.error(.App, "no framebuffer of %dx%d: %v", size.x, size.y, fb_err)
		return false
	}

	d.fb = fb
	d.painter.canvas = {tiles, &d.fb, &d.samples, &d.refine}
	defer painter_destroy(&d.painter)
	d.scaler = resolution.init(QUALITIES[0].fps, !options.fixed_size)
	set_quality(d, d.preferences.quality)

	d.panoramas, _ = catalogue.load_panoramas()
	d.now_ns = sdl3.GetTicksNS()
	if !load_first(d) {
		return false
	}
	defer if kept != "" {
		if now := preferences_now(d); now != d.preferences {
			preferences_save(kept, now)
		}
	}
	// A run of a given length draws every frame in turn, so that it can be repeated.
	if options.frame_limit == 0 {
		painter_start(&d.painter)
	}

	presented := 0
	previous_ns := sdl3.GetTicksNS()
	hidden_ns: u64 // when the window went out of sight, 0 while it is seen
	for d.running {
		if options.frame_limit > 0 && presented >= options.frame_limit {
			break
		}

		logs.set_frame(presented + 1)
		d.now_ns = sdl3.GetTicksNS()
		dt := clamp(f32(f64(d.now_ns - previous_ns) * 1e-9), 0, scene.MAX_FRAME_DT)
		previous_ns = d.now_ns
		event: sdl3.Event
		for sdl3.PollEvent(&event) {
			handle_event(d, event)
		}

		width, height: i32
		if sdl3.GetWindowSizeInPixels(d.window, &width, &height) &&
		   min(width, height) > 0 &&
		   (int(width) != d.fb.width || int(height) != d.fb.height) {
			still(d)
			resize_err := framebuffer.set_size(&d.fb, int(width), int(height))
			if resize_err != .None {
				logs.error(
					.Window,
					"the window cannot be drawn at %dx%d: %v",
					width,
					height,
					resize_err,
				)
				return false
			}

			logs.debug(.Window, "now %dx%d pixels", width, height)
			resolution.reset(&d.scaler)
			d.dirty = true
			d.resized_ns = d.now_ns
		}

		start_wanted(d)
		if loader_poll(&d.loader) {
			adopt(d)
			// Nothing moves on for the time this took, nor for a screenshot below.
			previous_ns, d.drawn_ns = sdl3.GetTicksNS(), 0
		}
		// A compositor holds back the frames of a window it does not show, which
		// stalls the loop and reads as a slow renderer. Nothing is drawn until
		// the window is back, and the wait stays out of the frame rate graph.
		if is_hidden(sdl3.GetWindowFlags(d.window)) {
			d.drawn_ns = 0
			if hidden_ns == 0 {
				hidden_ns = d.now_ns
				logs.debug(.Window, "not visible, drawing stops")
			}
			// Only the wait matters: the events are read by the next round.
			_ = sdl3.WaitEventTimeout(nil, HIDDEN_WAIT_MS)
		} else if hidden_ns != 0 {
			away := f64(d.now_ns - hidden_ns) * 1e-9
			logs.debug(.Window, "visible again after %.1f s", away)
			hidden_ns = 0
		}

		aspect := f32(d.fb.width) / f32(d.fb.height)
		if d.orbit.aspect != aspect && d.now_ns - d.resized_ns >= REFRAME_DELAY_NS {
			submeshes := d.model.assets.submeshes[:]
			orbit_reframe(&d.orbit, submeshes, d.model.ground.center, aspect)
		}

		held := sdl3.GetMouseState(nil, nil) != {} && !d.picker.pressed && !d.timeline.pressed
		if !held && turntable_due(d) {
			if d.turning_ns == 0 {
				d.turning_ns = d.now_ns
			}

			age := f32(f64(d.now_ns - d.turning_ns) / TURNTABLE_EASE_NS)
			orbit_rotate(&d.orbit, TURNTABLE_RATE * math.smoothstep(f32(0), 1, age) * dt, 0)
		} else {
			d.turning_ns = 0
		}

		moving := fly_step(d, dt) if d.flying else orbit_step(&d.orbit, dt, held)
		animation_advance(d, dt)
		moving ||= d.timeline.moved
		d.timeline.moved = false
		if d.screenshot {
			d.screenshot = false
			screenshot(d)
			previous_ns, d.drawn_ns = sdl3.GetTicksNS(), 0
		}

		show_alert(d)
		if failure := update_frame(d, moving); failure.what != "" {
			scene.report(failure)
			return false
		}

		present(d)
		presented += 1
		pulse_report(d)
		free_all(context.temp_allocator)
	}

	logs.info(.App, "window closed after %d frames", presented)
	fmt.printfln(
		"raster-odin: presented %d frames at %dx%d",
		presented,
		d.texture_size.x,
		d.texture_size.y,
	)
	return true
}
