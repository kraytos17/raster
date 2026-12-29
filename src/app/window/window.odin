package window

// The window: an orbit viewer over every model, with a free camera, scenery,
// debug views and an on-screen overlay.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "src:app/cli"
import "src:app/desktop"
import "src:app/scene"
import "src:app/window/content"
import "src:app/window/nav"
import "src:app/window/pacing"
import "src:app/window/prefs"
import "src:app/window/ui"
import backdrops "src:backdrop"
import cameras "src:camera"
import "src:catalogue"
import environments "src:environment"
import "src:framebuffer"
import "src:logs"
import materials "src:material"
import "src:post"
import "src:resolution"
import "src:texture"
import "src:tiled"
import "src:vmath"
import "vendor:sdl3"
import "vendor:sdl3/ttf"

// Time without the camera moved by hand before the model starts turning on its own.
// The keys that move the free camera, by where they are on the keyboard.
@(private, rodata)
FLY_KEYS := [nav.Fly_Key]sdl3.Scancode {
	.Forward = .W,
	.Back    = .S,
	.Left    = .A,
	.Right   = .D,
	.Down    = .Q,
	.Up      = .E,
}

@(private = "file")
TURNTABLE_DELAY_NS :: 5_000_000_000

@(private = "file")
TURNTABLE_RATE :: 0.28 // radians per second

// How long the turntable takes to reach that rate.
@(private = "file")
TURNTABLE_EASE_NS :: 1_500_000_000

// The value `step` after `value`, going round.
@(private)
cycle :: proc "contextless" (value: $E, step := 1) -> E where intrinsics.type_is_enum(E) {
	return E((int(value) + step) %% len(E))
}

@(private)
set_quality :: proc(d: ^State, chosen: prefs.Quality) {
	d.quality = chosen
	quality := prefs.QUALITIES[chosen]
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

	pacing.reset(&d.stats)
}

// Milliseconds from `since_ns` to now.
@(private = "file")
elapsed_ms :: proc(since_ns: u64) -> f64 {
	return f64(sdl3.GetTicksNS() - since_ns) * 1e-6
}

// Milliseconds from `from` to `to`.
@(private = "file")
ms_between :: proc(from, to: u64) -> f64 {
	return f64(to - from) * 1e-6
}

// How long the refined picture takes to give way to what has replaced it.
@(private = "file")
FADE_OUT_NS :: 300_000_000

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

// How often a resting picture being drawn looks for input.
@(private = "file")
INPUT_POLL_NS :: 1_000_000

// How often a hidden window looks for events.
@(private = "file")
HIDDEN_WAIT_MS :: 100

@(private)
Settings :: struct {
	view:     prefs.View_Mode,
	backdrop: backdrops.Style,
	toggles:  prefs.Toggles,
	overlay:  prefs.Overlay,
	help:     bool,
	log:      bool, // the latest messages are shown
}

// A streaming texture and its size.
@(private)
Stream :: struct {
	handle: ^sdl3.Texture,
	size:   [2]int,
}

// The refined picture appearing over the moving one.
@(private)
Appearing :: struct {
	since_ns: u64,
}

// The refined picture dissolving, as the one under it changed.
@(private)
Leaving :: struct {
	since_ns: u64,
	from:     f64, // how far it was shown then
}

@(private)
Refined_Phase :: union {
	Appearing,
	Leaving,
}

// A model to be shown.
@(private)
Model_Wish :: struct {
	index:   int,
	dropped: bool, // added to the list for this wish
}

// A picture shown on the model.
@(private)
Picture :: struct {
	texture: texture.Texture,
	path:    string, // owned
}

// A panorama's light, and what goes with it.
@(private)
Panorama_Light :: struct {
	sky:             content.Sky,
	path:            string, // owned
	exposure:        f32,
	vantage:         f32, // height the panorama counts as taken from
	former_backdrop: backdrops.Style, // to go back to without a panorama
}

// A bundled material drawn in place of the model's own; zero for none.
@(private)
Surface :: struct {
	material: ^materials.Loaded,
	path:     string, // owned
}

// The window and what is drawn into it.
@(private)
Display :: struct {
	window:   ^sdl3.Window,
	renderer: ^sdl3.Renderer,
	picture:  Stream, // the moving picture
	fonts:    ui.Fonts,
	hud:      Hud_Cache,
	drawn_ns: u64, // when the last moving frame was due on screen, 0 = none just was
}

// What is shown.
@(private)
Content :: struct {
	model:          ^content.Model, // on the heap: the renderer points into it
	index:          int,
	paths:          [dynamic]string, // of every model
	listing:        catalogue.Catalogue,
	panoramas:      catalogue.Panoramas,
	picture:        Maybe(Picture), // shown on the model in place of its base colours
	panorama:       Maybe(Panorama_Light), // lights the model in place of the studio
	surface:        Surface,
	failed_surface: string, // the last that did not load, for the next one to follow; owned
	image_path:     string, // the last picture that could be read either way; owned
}

// What is loading, and what waits for it.
@(private)
Loading :: struct {
	loader:     content.Loader,
	model:      Maybe(Model_Wish), // to load once the loader is free
	image:      Maybe(content.Request), // to load once the loader is free
	started_ns: u64,
}

// Where the model is seen from.
@(private)
Viewpoint :: struct {
	orbit:      nav.Orbit,
	flight:     Maybe(nav.Flight), // the free camera, in place of the orbit
	fly_speed:  f32, // times the usual, set with the wheel
	turning_ns: u64, // when the turntable set off, 0 = it is not turning
	input_ns:   u64, // last time the camera was moved by hand, 0 = turn at once
	resized_ns: u64, // last time the window changed size
}

// The view refined while it rests, and the picture of it.
@(private)
Refinement :: struct {
	sum:       framebuffer.Accumulator,
	picture:   Stream, // its average, drawn over the moving picture
	phase:     Refined_Phase, // nil = the refined picture is not shown
	scenery:   backdrops.Cache, // of the resting view
	polled_ns: u64, // when a resting picture last looked for input
}

// The frame on screen and what it is out of date with.
@(private)
Frame_State :: struct {
	now_ns:       u64,
	changed_ns:   u64, // last time the image moved
	loaded_ns:    u64,
	dirty:        bool, // the frame on screen is out of date
	fresh:        bool, // the model has not been drawn yet
	in_motion:    bool, // the last round drew a moving picture
	moving:       bool, // the frame on screen was drawn on the move
	supersampled: bool, // the frame on screen
	cost_ms:      f32, // of the frame on screen
}

// A short message over the picture.
@(private)
Toast :: struct {
	buffer:     [160]u8,
	length:     int,
	until_ns:   u64,
	alert_seen: int, // number of the last log record that needs no toast
}

@(private)
State :: struct {
	display:     Display,
	content:     Content,
	loading:     Loading,
	view:        Viewpoint,
	playback:    Playback,
	rest:        Refinement,
	frame:       Frame_State,
	stats:       pacing.Stats,
	toast:       Toast,
	picker:      Picker,
	settings:    Settings,
	quality:     prefs.Quality,
	kept:        prefs.Preferences, // as they were at the start
	scaler:      resolution.Scaler,
	tiles:       ^tiled.Renderer,
	options:     cli.Options,
	fb, samples: framebuffer.Framebuffer,
	running:     bool,
	screenshot:  bool,
}

@(private)
toast :: proc(d: ^State, format: string, args: ..any) {
	text := fmt.bprintf(d.toast.buffer[:], format, ..args)
	d.toast.length = len(text)
	// Not now_ns: a load can have run since the loop read it.
	d.toast.until_ns = sdl3.GetTicksNS() + 2_200_000_000
	logs.debug(.Window, "shown on screen: %s", text)
	// What was logged up to here led to this message, which says it better.
	d.toast.alert_seen = logs.count()
}

// Shows the last warning or error of the log, unless a toast has told of it already.
@(private = "file")
show_alert :: proc(d: ^State) {
	buffer: [110]u8
	if number, text := logs.latest_alert(buffer[:]); number > d.toast.alert_seen {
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
	if d.loading.loader.thread != nil {
		return
	}

	if wish, ok := d.loading.model.?; ok {
		request := content.Request{.Model, d.content.paths[wish.index], wish.dropped, 0}
		content.loader_start(
			&d.loading.loader,
			request,
			d.options.variant_arg,
			d.options.hard_shadows,
		)
		d.loading.model = nil
	} else if wanted, waiting := d.loading.image.?; waiting {
		content.loader_start(
			&d.loading.loader,
			wanted,
			d.options.variant_arg,
			d.options.hard_shadows,
		)
		cancel_image(d)
	} else {
		return
	}

	// A toast about something else would hide what is happening.
	d.toast.length = 0
	d.loading.started_ns = sdl3.GetTicksNS()
	logs.info(
		.Load,
		"loading %s %q",
		KIND_NAMES[d.loading.loader.request.kind],
		d.loading.loader.request.path,
	)
}

@(private = "file", rodata)
KIND_NAMES := [content.Request_Kind]string {
	.Model    = "model",
	.Image    = "image",
	.Picture  = "picture",
	.Panorama = "panorama",
	.Material = "material",
}

// How long the load that just finished took.
@(private = "file")
load_ms :: proc(d: ^State) -> f64 {
	return elapsed_ms(d.loading.started_ns)
}

// Asks for an image, in place of any still waiting to be loaded.
@(private)
want_image :: proc(
	d: ^State,
	kind: content.Request_Kind,
	path: string,
	dropped: bool,
	exposure: f32,
) {
	owned := strings.clone(path)
	cancel_image(d)
	d.loading.image = content.Request{kind, owned, dropped, exposure}
}

@(private)
cancel_image :: proc(d: ^State) {
	if wanted, waiting := d.loading.image.?; waiting {
		delete(wanted.path)
		d.loading.image = nil
	}
}

// The load of a kind that was asked for last: the one waiting, else the one running.
@(private)
requested :: proc(
	d: ^State,
	kind: content.Request_Kind,
) -> (
	request: content.Request,
	found: bool,
) {
	if wanted, waiting := d.loading.image.?; waiting && wanted.kind == kind {
		return wanted, true
	}
	if d.loading.loader.thread != nil && d.loading.loader.request.kind == kind {
		return d.loading.loader.request, true
	}
	return {}, false
}

@(private)
remove_picture :: proc(d: ^State) {
	if picture, shown := &d.content.picture.?; shown {
		texture.destroy(&picture.texture)
		delete(picture.path)
		d.content.picture = nil
	}
	d.frame.dirty = true
}

// move_sun, and a panorama with it. Its picture turns as a whole, but only its sun
// can rise: the horizon has to stay level. The sky and the light change with it.
@(private)
aim :: proc(d: ^State, turn, lift: int) -> bool {
	model := d.content.model
	content.move_sun(model, turn, lift) or_return
	panorama, lit := &d.content.panorama.?
	if !lit {
		return true
	}

	environment := &panorama.sky.environment
	environment.turn = environments.turn_by(math.to_radians(f32(model.sun_turn)))
	shown: vmath.Vec3
	if model.sun_lift != 0 {
		shown = content.sun(model)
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

// The sun of the panorama, if one lights the model.
@(private = "file")
panorama_sun :: proc(d: ^State) -> Maybe(environments.Sun) {
	if panorama, lit := &d.content.panorama.?; lit {
		return content.sun_of_sky(&panorama.sky)
	}
	return nil
}

// Puts the panorama's sun, or the model's own, over the model again.
@(private = "file")
relight :: proc(d: ^State) {
	d.content.model.sky_sun = panorama_sun(d)
	aim(d, 0, 0)
	if d.content.model.draws > 0 {
		update_shadows(d.content.model, d.tiles, .Soft_Shadows in d.settings.toggles)
	}
}

// Back to the lighting and backdrop there were before a panorama.
@(private)
remove_sky :: proc(d: ^State) {
	panorama, lit := &d.content.panorama.?
	if !lit {
		return
	}

	environments.destroy_ibl(&panorama.sky.environment)
	delete(panorama.path)
	d.settings.backdrop = panorama.former_backdrop
	d.content.panorama = nil
	d.content.model.sun_turn, d.content.model.sun_lift = 0, 0
	relight(d)
	d.frame.dirty = true
}

// Takes what the loader finished.
@(private = "file")
adopt :: proc(d: ^State) -> bool {
	defer content.loader_release(&d.loading.loader)
	switch d.loading.loader.request.kind {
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
	if d.content.surface.material != nil {
		materials.destroy(d.content.surface.material)
		free(d.content.surface.material)
	}

	delete(d.content.surface.path)
	d.content.surface = {}
	d.frame.dirty = true
}

@(private = "file")
adopt_surface :: proc(d: ^State) -> bool {
	path := d.loading.loader.request.path
	material, loaded := d.loading.loader.result.(^materials.Loaded)
	if !loaded {
		delete(d.content.failed_surface)
		d.content.failed_surface = strings.clone(path)
		if d.loading.loader.error == .FileNotFound {
			toast(d, "%s needs its textures: run just fetch-showcase", content.model_name(path))
		} else {
			toast(
				d,
				"could not load %s: %s",
				content.model_name(path),
				content.error_text(d.loading.loader.error),
			)
		}
		return false
	}

	remove_surface(d)
	d.content.surface = {material, strings.clone(path)}
	d.loading.loader.result = nil
	content.add_tangents(d.content.model)
	logs.info(.Load, "material %q ready in %.0f ms", path, load_ms(d))
	toast(d, "material: %s", content.model_name(path))
	return true
}

@(private = "file")
adopt_image :: proc(d: ^State) -> bool {
	request := d.loading.loader.request
	if d.loading.loader.error != .None {
		reason := content.error_text(d.loading.loader.error)
		if d.loading.loader.error == .MalformedImage {
			reason = "the picture is damaged"
		}

		toast(d, "could not load %s: %s", content.model_name(request.path), reason)
		return false
	}

	if !strings.equal_fold(os.ext(request.path), ".hdr") {
		path := strings.clone(request.path)
		delete(d.content.image_path)
		d.content.image_path = path
	}
	switch &image in d.loading.loader.result {
	case texture.Texture:
		adopt_picture(d, &image)
	case content.Sky:
		adopt_panorama(d, &image) or_return
	case ^content.Model, ^materials.Loaded:
		return false
	}

	d.frame.dirty = true
	return true
}

@(private = "file")
adopt_picture :: proc(d: ^State, image: ^texture.Texture) {
	path := d.loading.loader.request.path
	// Read the other way, it is no longer the panorama.
	if panorama, lit := d.content.panorama.?; lit && panorama.path == path {
		remove_sky(d)
	}

	remove_picture(d)
	d.content.picture = Picture{image^, strings.clone(path)}
	d.loading.loader.result = nil
	logs.info(.Load, "picture %q ready in %.0f ms", path, load_ms(d))
	toast(d, "picture applied, Backspace to restore")
}

@(private = "file")
adopt_panorama :: proc(d: ^State, image: ^content.Sky) -> bool {
	request := d.loading.loader.request
	name := content.model_name(request.path)
	former, lit := d.content.panorama.?
	// A reload at another exposure is moot once the panorama is gone.
	if !request.dropped && !(lit && former.path == request.path) {
		logs.debug(.Load, "%s is no longer wanted, thrown away", name)
		return false
	}
	if picture, shown := d.content.picture.?; shown && picture.path == request.path {
		remove_picture(d)
	}

	next := Panorama_Light {
		sky             = image^,
		path            = strings.clone(request.path),
		exposure        = request.exposure,
		vantage         = former.vantage,
		former_backdrop = former.former_backdrop if lit else d.settings.backdrop,
	}
	d.loading.loader.result = nil
	if current, was_lit := &d.content.panorama.?; was_lit {
		environments.destroy_ibl(&current.sky.environment)
		delete(current.path)
	}

	sun_text := "no sun"
	if next.sky.has_sun {
		height := math.to_degrees(math.asin(clamp(next.sky.sun.toward.y, -1, 1)))
		sun_text = fmt.tprintf("sun %.0f° high", height)
	}

	logs.info(
		.Load,
		"panorama %q ready in %.0f ms, exposure %.2f, %s",
		request.path,
		load_ms(d),
		next.exposure,
		sun_text,
	)
	if request.dropped {
		d.settings.backdrop = .Sky
		d.content.model.sun_turn, d.content.model.sun_lift = 0, 0
		listed, _ := catalogue.find_panorama(&d.content.panoramas, name)
		next.vantage = listed.height
		if listed.note != "" {
			toast(d, "%s", listed.note)
		} else {
			toast(d, "panorama applied, - and = set exposure, Backspace to restore")
		}
	} else {
		toast(d, "exposure %.2f", next.exposure)
	}
	d.content.panorama = next
	relight(d)
	return true
}

// Takes a model that could not be loaded out of the list.
@(private = "file")
unlist_model :: proc(d: ^State, index: int) {
	delete(d.content.paths[index])
	ordered_remove(&d.content.paths, index)
	d.content.index -= int(d.content.index > index)
	if wish, wished := d.loading.model.?; wished && wish.index > index {
		d.loading.model = Model_Wish{wish.index - 1, wish.dropped}
	}
	if d.picker.open && d.picker.kind == .Models {
		list_entries(d, .Models)
	}
}

// Shows a loaded model, the one at `index` of the list, in place of the current one.
@(private = "file")
install_model :: proc(d: ^State, model: ^content.Model, index: int) {
	content.model_destroy(d.content.model)
	free(d.content.model)
	d.content.model = model
	d.content.index = index
	if d.picker.open && d.picker.kind == .Models {
		d.picker.current = d.content.index
	}

	set_flying(d, false)
	remove_picture(d)
	if d.content.surface.material != nil {
		content.add_tangents(d.content.model)
	}

	d.content.model.sky_sun = panorama_sun(d)
	aim(d, 0, 0)
	aspect := f32(d.fb.width) / f32(d.fb.height)
	ground := &d.content.model.ground
	view := catalogue.DEFAULT_VIEW
	if entry, listed := catalogue.find(
		&d.content.listing,
		content.model_name(d.content.paths[index]),
	); listed {
		view = entry.view
	}

	d.view.orbit = nav.orbit_init(
		d.content.model.assets.submeshes[:],
		ground.center,
		ground.radius,
		aspect,
		view,
	)
	title := fmt.ctprintf("raster-odin — %s", content.model_name(d.content.paths[index]))
	sdl3.SetWindowTitle(d.display.window, title)
	d.playback.clips = d.content.model.clips
	// A new model plays, as it was made to.
	d.playback = {}
	d.toast.length = 0

	// The new model starts at full size, and fades in once it is drawn.
	resolution.reset(&d.scaler)
	pacing.pulse_reset(&d.stats.pulse)
	d.frame.loaded_ns = 0
	d.frame.fresh = true
	// The variant argument names a variant of the first model only.
	d.options.variant_arg = ""
	if d.content.model.draws > 0 {
		update_shadows(d.content.model, d.tiles, .Soft_Shadows in d.settings.toggles)
	}

	logs.info(
		.Load,
		"%s loaded in %.0f ms: %d triangles in %d meshes, %d animations, %d variants, radius %.3f",
		content.model_name(d.content.paths[index]),
		load_ms(d),
		d.content.model.triangles,
		d.content.model.draws,
		d.content.model.clips,
		len(d.content.model.assets.variant_names),
		d.content.model.ground.radius,
	)

	d.view.input_ns = sdl3.GetTicksNS()
	d.frame.dirty = true
}

// The new model replaces the current one, which stays on failure.
@(private = "file")
adopt_model :: proc(d: ^State) -> bool {
	request := d.loading.loader.request
	index, found := slice.linear_search(d.content.paths[:], request.path)
	assert(found)
	model, loaded := d.loading.loader.result.(^content.Model)
	wish, wished := d.loading.model.?
	if !loaded {
		reason := content.error_text(d.loading.loader.error)
		toast(d, "could not load %s: %s", content.model_name(request.path), reason)
		// A dropped file that turns out not to load leaves the list again.
		if request.dropped && !(wished && wish.index == index) {
			unlist_model(d, index)
		}
		return false
	}
	// Something else was asked for meanwhile.
	if wished && wish.index != index {
		logs.debug(.Load, "%s is no longer wanted, thrown away", content.model_name(request.path))
		return false
	}

	d.loading.model = nil
	d.loading.loader.result = nil
	install_model(d, model, index)
	return true
}

// Loads the first model that works, starting at d.index.
@(private = "file")
load_first :: proc(d: ^State) -> bool {
	first := d.content.index
	for offset in 0 ..< len(d.content.paths) {
		d.loading.model = Model_Wish {
			index = (first + offset) % len(d.content.paths),
		}
		start_wanted(d)
		// Say what is happening: loading can take a moment.
		present(d)
		content.loader_wait(&d.loading.loader)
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
// The texture is made or remade when its size is not theirs.
@(private = "file")
upload :: proc(d: ^State, stream: ^Stream, frame: framebuffer.Framebuffer) -> scene.Failure {
	width, height := frame.width, frame.height
	if stream.size != {width, height} {
		sdl3.DestroyTexture(stream.handle)
		stream.handle = sdl3.CreateTexture(
			d.display.renderer,
			.ARGB8888,
			.STREAMING,
			i32(width),
			i32(height),
		)
		if stream.handle == nil {
			logs.error(.Sdl, "no texture of %dx%d: %s", width, height, sdl3.GetError())
			return {.Texture, .None}
		}

		sdl3.SetTextureScaleMode(stream.handle, .LINEAR)
		sdl3.SetTextureBlendMode(stream.handle, sdl3.BLENDMODE_BLEND)
		stream.size = {width, height}
		logs.debug(.Window, "picture is %dx%d now", width, height)
	}

	start := time.tick_now()
	defer pacing.record_stage(&d.stats, .Upload, &start, !d.frame.supersampled)
	if !sdl3.UpdateTexture(stream.handle, nil, raw_data(frame.color), i32(width * 4)) {
		logs.error(.Sdl, "cannot fill a texture of %dx%d: %s", width, height, sdl3.GetError())
	}
	return {}
}

// Whether less than full quality was asked for, moving or not.
@(private = "file")
is_reduced :: proc(d: ^State) -> bool {
	fixed, ok := d.scaler.fixed.?
	return ok && fixed < 1
}

// Whether the user did something that the window should answer before going on with a
// resting picture, which takes long for a large window. The events stay queued.
@(private = "file")
input_waiting :: proc(data: rawptr) -> bool {
	d := (^State)(data)
	now := sdl3.GetTicksNS()
	if now - d.rest.polled_ns < INPUT_POLL_NS {
		return false
	}

	d.rest.polled_ns = now
	sdl3.PumpEvents()
	for type in ([?]sdl3.EventType{.MOUSE_BUTTON_DOWN, .MOUSE_WHEEL, .KEY_DOWN, .DROP_FILE, .WINDOW_PIXEL_SIZE_CHANGED, .QUIT}) {
		if sdl3.HasEvent(type) {
			return true
		}
	}
	// The free camera turns with the pointer alone.
	return is_flying(d) && sdl3.HasEvent(.MOUSE_MOTION)
}

// `pace_ns` for the quality and the display in use.
@(private = "file")
pace :: proc(d: ^State) -> u64 {
	refresh: f32
	if d.display.window != nil {
		if mode := sdl3.GetCurrentDisplayMode(sdl3.GetDisplayForWindow(d.display.window));
		   mode != nil {
			refresh = mode.refresh_rate
		}
	}
	return pacing.pace_ns(refresh, prefs.QUALITIES[d.quality].fps)
}

// What the pulse says of the run besides its frames.
@(private = "file")
report :: proc(d: ^State) -> pacing.Report {
	return {
		now_ns = d.frame.now_ns,
		size = d.display.picture.size,
		full_height = d.fb.height,
		quality = prefs.QUALITIES[d.quality].name,
		target_fps = shown_fps(d),
		at_smallest = d.scaler.level >= d.scaler.coarsest,
		model = content.model_name(d.content.paths[d.content.index]),
	}
}

// The frame rate moving pictures are held to, 0 for no limit.
@(private)
shown_fps :: proc(d: ^State) -> int {
	interval := pace(d)
	return 0 if interval == 0 else int(math.round(1e9 / f64(interval)))
}

// `present`, holding moving pictures back until they are due, and counting how long
// each stayed up.
@(private = "file")
present_paced :: proc(d: ^State) {
	if !d.frame.in_motion {
		d.display.drawn_ns = 0
		present(d)
		return
	}

	// All that takes time comes before the wait: the overlay is drawn anew ten times
	// a second, which would make those pictures late.
	compose(d)
	sdl3.FlushRenderer(d.display.renderer)
	now := sdl3.GetTicksNS()
	due := now
	interval := pace(d)
	if d.display.drawn_ns != 0 && interval > 0 {
		due = d.display.drawn_ns + interval
		if now < due {
			sdl3.DelayPrecise(due - now)
		}
		// A late picture is shown at once, and the next is due counting from it.
		due = max(due, now)
	}

	sdl3.RenderPresent(d.display.renderer)
	// The graph shows the rate on screen, waiting for the display included, not just
	// what drawing costs.
	if d.display.drawn_ns != 0 {
		ms := f32(ms_between(d.display.drawn_ns, due))
		pacing.history_add(&d.stats.history, ms)
		pacing.pulse_frame(&d.stats, ms, now)
	}
	d.display.drawn_ns = due
}

// Adds one more image to the resting view's average, if it still wants any.
@(private = "file")
refine :: proc(d: ^State) -> scene.Failure {
	target := REFINE_SAMPLES if .Supersample in d.settings.toggles else 1
	if d.rest.sum.count >= target {
		return {}
	}

	width, height := resolution.extent(&d.scaler, d.fb.width, d.fb.height, true)
	if err := framebuffer.accumulator_fit(&d.rest.sum, width, height); err != .None {
		return {.Refine, err}
	}
	if d.rest.sum.count == 0 {
		d.rest.scenery.kept = false
	}

	start := sdl3.GetTicksNS()
	tiled.interrupt_when(d.tiles, input_waiting, d)
	// The offsets smooth the edges; the filter is only for a lone image.
	frame, failure := render_frame(
		d,
		width,
		height,
		false,
		framebuffer.sample_offset(d.rest.sum.count) if target > 1 else {},
		target == 1 && .Antialias in d.settings.toggles,
		is_reduced(d),
		cache = &d.rest.scenery if target > 1 else nil,
	)

	cut_short := tiled.interrupted(d.tiles)
	tiled.interrupt_when(d.tiles, nil, nil)
	// Half an image is left out of the average and drawn again.
	if failure.step != .None || cut_short {
		return failure
	}

	resolution.estimate(&d.scaler, elapsed_ms(start))
	post.accumulate(&d.rest.sum, frame.color, &d.tiles.state.executor)
	if d.rest.sum.count < min(SHOW_SAMPLES, target) {
		return {}
	}
	if failure = upload(d, &d.rest.picture, frame); failure.step != .None {
		return failure
	}
	if d.rest.phase == nil {
		d.rest.phase = Appearing{sdl3.GetTicksNS()}
	}
	return {}
}

// How far a picture that began to appear at `since_ns` has at `now`, 0 to 1.
@(private = "file")
appeared :: proc(since_ns, now: u64) -> f64 {
	return min(f64(now - since_ns) / FADE_IN_NS, 1)
}

// Lets the refined picture go, as the one under it has changed: dissolving where both
// are seen from the same place or nearly, else at once.
@(private)
drop_refined :: proc(d: ^State, dissolve: bool) {
	if !dissolve {
		d.rest.phase = nil
		return
	}
	if shown, ok := d.rest.phase.(Appearing); ok {
		now := sdl3.GetTicksNS()
		d.rest.phase = Leaving{now, appeared(shown.since_ns, now)}
	}
}

// Whether a picture is appearing or fading away. A pass of a large window takes long
// enough to turn either into a jump, so refining waits.
@(private = "file")
fading :: proc(d: ^State) -> bool {
	switch phase in d.rest.phase {
	case Appearing:
		return sdl3.GetTicksNS() - phase.since_ns < FADE_IN_NS
	case Leaving:
		return true
	}
	return false
}

// Draws an animated model unseen until the render size it can keep up is found,
// so that it does not visibly coarsen once it is on screen.
@(private = "file")
settle :: proc(d: ^State) -> scene.Failure {
	// Enough decisions to get from the largest size to the smallest.
	for _ in 0 ..< 3 * resolution.WINDOW {
		width, height := resolution.extent(&d.scaler, d.fb.width, d.fb.height, false)
		start := sdl3.GetTicksNS()
		frame, failure := render_frame(
			d,
			width,
			height,
			false,
			{},
			.Antialias in d.settings.toggles,
			true,
		)
		if failure.step == .None {
			// Timed like a shown frame, upload included.
			failure = upload(d, &d.display.picture, frame)
		}
		if failure.step != .None {
			return failure
		}

		resolution.record(&d.scaler, elapsed_ms(start))
		d.playback.time += 1.0 / resolution.MAX_FPS
	}

	d.playback.time = 0
	return {}
}

// Redraws the frame if anything it shows has changed.
@(private = "file")
update_frame :: proc(d: ^State, moving: bool) -> scene.Failure {
	animating := animation_running(d)
	if moving || animating {
		d.frame.changed_ns = d.frame.now_ns
	}

	shaded := is_shaded(d.settings.view)
	if d.frame.fresh && animating && shaded && d.scaler.fixed == nil {
		if failure := settle(d); failure.step != .None {
			return failure
		}
	}

	// The first picture of a still model is made at once, not after a rest.
	resting :=
		!animating &&
		(d.frame.fresh || !moving && d.frame.now_ns - d.frame.changed_ns >= REST_DELAY_NS)
	if !d.frame.dirty && !moving && !animating && !d.frame.fresh {
		d.frame.in_motion = false
		return refine(d) if resting && shaded && !fading(d) else {}
	}

	return draw_picture(d, moving, resting, shaded, animating)
}

// Draws the frame anew and puts it in the picture's texture.
@(private = "file")
draw_picture :: proc(d: ^State, moving, resting, shaded, animating: bool) -> scene.Failure {
	turning := d.view.turning_ns != 0 && !animating
	// The debug views are cheap enough to draw at full size all the time.
	width, height := resolution.extent(&d.scaler, d.fb.width, d.fb.height, resting || !shaded)
	// Only behind a load: it takes several times an ordinary frame.
	supersample :=
		d.frame.fresh &&
		resting &&
		shaded &&
		!is_reduced(d) &&
		.Supersample in d.settings.toggles &&
		width * height <= framebuffer.SUPERSAMPLE_MAX_PIXELS

	// Not where every pixel was asked for, nor across a change of anything but the view.
	reuse := !resting && shaded && d.scaler.fixed != 1
	if d.frame.dirty || d.frame.fresh {
		tiled.forget_history(d.tiles)
	}

	remembered := tiled.has_history(d.tiles, width, height)
	d.stats.last = {}
	start := sdl3.GetTicksNS()
	frame, failure := render_frame(
		d,
		width,
		height,
		supersample,
		{},
		.Antialias in d.settings.toggles,
		!resting || is_reduced(d),
		reuse,
	)
	if failure.step == .None {
		failure = upload(d, &d.display.picture, frame)
	}
	if failure.step != .None {
		return failure
	}

	// The picture changed: what was refined is stale. It dissolves where the camera
	// holds still, or sets off as slowly as the turntable does; a view moved by hand
	// has left it behind.
	d.rest.sum.count = 0
	drop_refined(d, !moving || turning)
	now := sdl3.GetTicksNS()
	d.frame.cost_ms = f32(ms_between(start, now))
	if !resting {
		// A frame that others will reuse, but had none to reuse itself, costs more than
		// they will.
		first := !remembered && tiled.has_history(d.tiles, width, height)
		if shaded && !first {
			resolution.record(&d.scaler, f64(d.frame.cost_ms))
		}
	}
	if resting && shaded && !supersample {
		resolution.estimate(&d.scaler, f64(d.frame.cost_ms))
	}

	d.frame.in_motion = !resting
	d.frame.supersampled = supersample
	d.frame.moving = !resting
	d.frame.dirty = false
	if d.frame.fresh {
		d.frame.fresh = false
		d.frame.loaded_ns = sdl3.GetTicksNS()
		d.frame.changed_ns = 0
	}
	return {}
}

@(private = "file")
present :: proc(d: ^State) {
	compose(d)
	sdl3.RenderPresent(d.display.renderer)
}

// Draws the window's picture and overlay, ready to be shown.
@(private = "file")
compose :: proc(d: ^State) {
	sdl3.SetRenderDrawColor(
		d.display.renderer,
		BACKGROUND >> 16 & 0xFF,
		BACKGROUND >> 8 & 0xFF,
		BACKGROUND & 0xFF,
		0xFF,
	)
	sdl3.RenderClear(d.display.renderer)
	if d.display.picture.handle != nil {
		sdl3.RenderTexture(d.display.renderer, d.display.picture.handle, nil, nil)
	}

	now := sdl3.GetTicksNS()
	switch phase in d.rest.phase {
	case Appearing:
		sdl3.SetTextureAlphaMod(d.rest.picture.handle, u8(255 * appeared(phase.since_ns, now)))
		sdl3.RenderTexture(d.display.renderer, d.rest.picture.handle, nil, nil)
	case Leaving:
		left := 1 - f64(now - phase.since_ns) / FADE_OUT_NS
		if left <= 0 {
			d.rest.phase = nil
		} else {
			sdl3.SetTextureAlphaMod(d.rest.picture.handle, u8(255 * phase.from * left))
			sdl3.RenderTexture(d.display.renderer, d.rest.picture.handle, nil, nil)
		}
	}
	draw_overlay(d)
}

// The camera the frame is drawn from.
@(private)
view_camera :: proc(d: ^State) -> cameras.Camera {
	flight, aloft := d.view.flight.?
	if !aloft {
		return nav.orbit_camera(d.view.orbit)
	}

	camera := flight.camera
	nav.fly_planes(&camera, d.content.model.ground.center, d.content.model.ground.radius)
	return camera
}

// Whether the free camera is in use, in place of the orbit.
@(private)
is_flying :: proc(d: ^State) -> bool {
	return d.view.flight != nil
}

// Takes off from where the orbit camera is, or returns to it. The mouse is
// captured while flying, so that it can turn without end.
@(private)
set_flying :: proc(d: ^State, flying: bool) {
	if is_flying(d) == flying {
		return
	}

	d.view.flight = nil
	if flying {
		d.view.flight = nav.Flight {
			camera = nav.orbit_camera(d.view.orbit),
		}
	}
	capture_mouse(d, flying)
	eye := view_camera(d).position
	logs.debug(.Input, "free camera %v at %.3f %.3f %.3f", flying, eye.x, eye.y, eye.z)
	if !flying {
		// Back to another place; taking off starts from the same one.
		d.frame.dirty = true
		hold_turntable(d)
	}
}

// Hides the pointer and reads only how the mouse moves.
@(private)
capture_mouse :: proc(d: ^State, captured: bool) {
	if !sdl3.SetWindowRelativeMouseMode(d.display.window, captured) && captured {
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
	flight, aloft := &d.view.flight.?
	if !aloft {
		return false
	}

	held := sdl3.GetKeyboardState(nil)
	keys: bit_set[nav.Fly_Key]
	for scancode, key in FLY_KEYS {
		// They type in the list while it is open.
		if held[int(scancode)] && !d.picker.open {
			keys += {key}
		}
	}

	// The speed follows the size of the scene, so that it feels the same in any.
	speed := d.content.model.ground.radius * d.view.fly_speed
	if held[int(sdl3.Scancode.LSHIFT)] || held[int(sdl3.Scancode.RSHIFT)] {
		speed *= nav.FLY_BOOST
	}

	moved := nav.fly_move(&flight.camera, &flight.velocity, keys, speed, dt) || flight.looked
	flight.looked = false
	if moved {
		hold_turntable(d)
	}
	return moved
}

// Whether the model turns on its own now, unless a mouse button is held.
@(private)
turntable_due :: proc(d: ^State) -> bool {
	if is_flying(d) || d.view.orbit.inside || .Turntable not_in d.settings.toggles {
		return false
	}
	return(
		d.view.input_ns == 0 ||
		d.frame.now_ns - min(d.frame.now_ns, d.view.input_ns) > TURNTABLE_DELAY_NS \
	)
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
	sdl3.GetWindowSizeInPixels(d.display.window, &width, &height)
	display: sdl3.DisplayMode
	if mode := sdl3.GetCurrentDisplayMode(sdl3.GetDisplayForWindow(d.display.window));
	   mode != nil {
		display = mode^
	}
	logs.info(
		.Window,
		"window %dx%d pixels at scale %.2f, %s video, %s renderer, display %dx%d at %.0f Hz, late frames shown at once: %v",
		width,
		height,
		sdl3.GetWindowDisplayScale(d.display.window),
		sdl3.GetCurrentVideoDriver(),
		sdl3.GetRendererName(d.display.renderer),
		display.w,
		display.h,
		display.refresh_rate,
		late_at_once,
	)
}

// Frees what a State holds, but for the window and its textures, and the State.
@(private)
state_destroy :: proc(d: ^State) {
	content.loader_destroy(&d.loading.loader)
	cancel_image(d)
	remove_picture(d)
	if panorama, lit := &d.content.panorama.?; lit {
		environments.destroy_ibl(&panorama.sky.environment)
		delete(panorama.path)
	}
	delete(d.content.image_path)
	content.model_destroy(d.content.model)
	free(d.content.model)
	for path in d.content.paths {
		delete(path)
	}

	delete(d.content.paths)
	catalogue.destroy(&d.content.listing)
	catalogue.destroy_panoramas(&d.content.panoramas)
	remove_surface(d)
	delete(d.content.failed_surface)
	ui.list_destroy(&d.picker.list)
	framebuffer.destroy(&d.fb)
	framebuffer.destroy(&d.samples)
	framebuffer.accumulator_destroy(&d.rest.sum)
	backdrops.cache_destroy(&d.rest.scenery)
	free(d)
}

// The window asked for: the arguments' size, else the one kept.
@(private = "file")
window_request :: proc(
	mode: cli.Window_Mode,
	kept: prefs.Preferences,
) -> (
	size: [2]int,
	flags: sdl3.WindowFlags,
) {
	size = mode.size.? or_else [2]int{cli.WINDOW_WIDTH, cli.WINDOW_HEIGHT}
	flags = {.RESIZABLE, .HIGH_PIXEL_DENSITY}
	if mode.size == nil {
		if kept.size != {} {
			size = kept.size
		}
		if kept.maximized {
			flags += {.MAXIMIZED}
		}
	}
	return
}

// Lists the models and points at the one the arguments name, adding it if need be.
@(private = "file")
list_wanted :: proc(d: ^State) {
	d.content.listing, _ = catalogue.load()
	content.list_models(&d.content.paths, &d.content.listing)
	wanted := d.options.gltf_path
	if wanted == "" {
		return
	}
	if index, found := slice.linear_search(d.content.paths[:], wanted); found {
		d.content.index = index
		return
	}
	d.content.index = len(d.content.paths)
	append(&d.content.paths, strings.clone(wanted))
}

// What the main loop keeps from one round to the next.
@(private = "file")
Loop :: struct {
	presented:   int,
	previous_ns: u64,
	hidden_ns:   u64, // when the window went out of sight, 0 while it is seen
}

// One round of the main loop: events, loads, motion, and the frame if it is due. False
// if the window has to close because of a failure.
@(private = "file")
frame_step :: proc(d: ^State, loop: ^Loop) -> bool {
	logs.set_frame(loop.presented + 1)
	d.frame.now_ns = sdl3.GetTicksNS()
	dt := clamp(f32(f64(d.frame.now_ns - loop.previous_ns) * 1e-9), 0, scene.MAX_FRAME_DT)
	loop.previous_ns = d.frame.now_ns
	event: sdl3.Event
	for sdl3.PollEvent(&event) {
		handle_event(d, event)
	}
	follow_resize(d) or_return

	start_wanted(d)
	if content.loader_poll(&d.loading.loader) {
		adopt(d)
		// Nothing moves on for the time this took, nor for a screenshot below.
		loop.previous_ns, d.display.drawn_ns = sdl3.GetTicksNS(), 0
	}
	if wait_hidden(d, loop) {
		return true
	}

	moving := move_view(d, dt)
	if d.screenshot {
		d.screenshot = false
		screenshot(d)
		loop.previous_ns, d.display.drawn_ns = sdl3.GetTicksNS(), 0
	}

	show_alert(d)
	if failure := update_frame(d, moving); failure.step != .None {
		scene.report(failure)
		return false
	}

	present_paced(d)
	loop.presented += 1
	pacing.pulse_report(&d.stats, report(d))
	return true
}

// Resizes the framebuffer with the window. False if it cannot.
@(private = "file")
follow_resize :: proc(d: ^State) -> bool {
	width, height: i32
	if !sdl3.GetWindowSizeInPixels(d.display.window, &width, &height) ||
	   min(width, height) <= 0 ||
	   (int(width) == d.fb.width && int(height) == d.fb.height) {
		return true
	}
	if err := framebuffer.set_size(&d.fb, int(width), int(height)); err != .None {
		logs.error(.Window, "the window cannot be drawn at %dx%d: %v", width, height, err)
		return false
	}

	logs.debug(.Window, "now %dx%d pixels", width, height)
	resolution.reset(&d.scaler)
	drop_refined(d, false)
	d.frame.dirty = true
	d.view.resized_ns = d.frame.now_ns
	return true
}

// A compositor holds back the frames of a window it does not show, which stalls the
// loop and reads as a slow renderer. Nothing is drawn until the window is back, and the
// wait stays out of the frame rate graph. True if this round draws nothing.
@(private = "file")
wait_hidden :: proc(d: ^State, loop: ^Loop) -> bool {
	if !is_hidden(sdl3.GetWindowFlags(d.display.window)) {
		if loop.hidden_ns != 0 {
			away := f64(d.frame.now_ns - loop.hidden_ns) * 1e-9
			logs.debug(.Window, "visible again after %.1f s", away)
			loop.hidden_ns = 0
		}
		return false
	}

	d.display.drawn_ns = 0
	if loop.hidden_ns == 0 {
		loop.hidden_ns = d.frame.now_ns
		logs.debug(.Window, "not visible, drawing stops")
	}

	_ = sdl3.WaitEventTimeout(nil, HIDDEN_WAIT_MS)
	// A run for so many frames has to end wherever its window is.
	return d.options.frame_limit == 0
}

// Moves the camera and the animation on by `dt` seconds. True if anything moved.
@(private = "file")
move_view :: proc(d: ^State, dt: f32) -> bool {
	aspect := f32(d.fb.width) / f32(d.fb.height)
	if d.view.orbit.aspect != aspect && d.frame.now_ns - d.view.resized_ns >= REFRAME_DELAY_NS {
		submeshes := d.content.model.assets.submeshes[:]
		nav.orbit_reframe(&d.view.orbit, submeshes, d.content.model.ground.center, aspect)
	}

	held := sdl3.GetMouseState(nil, nil) != {} && !d.picker.pressed && d.playback.drag == .None
	turn_table(d, dt, held)
	moving := fly_step(d, dt) if is_flying(d) else nav.orbit_step(&d.view.orbit, dt, held)
	animation_advance(d, dt)
	moving ||= d.playback.moved
	d.playback.moved = false
	return moving
}

// Turns the model on its own, easing into it, when it is due.
@(private = "file")
turn_table :: proc(d: ^State, dt: f32, held: bool) {
	if held || !turntable_due(d) {
		d.view.turning_ns = 0
		return
	}
	if d.view.turning_ns == 0 {
		d.view.turning_ns = d.frame.now_ns
	}

	age := f32(f64(d.frame.now_ns - d.view.turning_ns) / TURNTABLE_EASE_NS)
	nav.orbit_rotate(&d.view.orbit, TURNTABLE_RATE * math.smoothstep(f32(0), 1, age) * dt, 0)
}

// The window. False, with the reason printed, when it could not start or
// stopped because of a failure.
run :: proc(options: cli.Options, tiles: ^tiled.Renderer) -> bool {
	d := new(State)
	d^ = {
		content = {model = new(content.Model)},
		tiles = tiles,
		options = options,
		running = true,
	}
	defer state_destroy(d)

	// Not the temporary string: that is freed with every frame.
	kept := "" if options.frame_limit > 0 else strings.clone(prefs.path())
	defer delete(kept)
	preferences_apply(d, prefs.load(kept) if kept != "" else prefs.DEFAULT)
	size, flags := window_request(options.mode.(cli.Window_Mode), d.kept)
	list_wanted(d)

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
		&d.display.window,
		&d.display.renderer,
	) {
		logs.error(.Sdl, "no window: %s", sdl3.GetError())
		return false
	}
	defer sdl3.DestroyWindow(d.display.window)
	defer sdl3.DestroyRenderer(d.display.renderer)
	defer sdl3.DestroyTexture(d.display.picture.handle)
	defer sdl3.DestroyTexture(d.rest.picture.handle)
	defer sdl3.DestroyTexture(d.display.hud.texture)

	desktop.set_icon(d.display.window)
	sdl3.SetWindowMinimumSize(d.display.window, desktop.MIN_WIDTH, desktop.MIN_HEIGHT)
	if !ttf.Init() {
		logs.error(.Sdl, "no fonts: %s", sdl3.GetError())
		return false
	}

	defer ttf.Quit()
	defer ui.fonts_destroy(&d.display.fonts)
	if !ui.fonts_init(&d.display.fonts, d.display.renderer) {
		logs.error(.Sdl, "the overlay's fonts did not open: %s", sdl3.GetError())
		return false
	}

	// Paces the loop while nothing needs rendering. Where the display allows it, a late
	// frame is shown at once: waiting for the next refresh would turn 50 fps into 30.
	adaptive := sdl3.SetRenderVSync(d.display.renderer, sdl3.RENDERER_VSYNC_ADAPTIVE)
	if !adaptive {
		sdl3.SetRenderVSync(d.display.renderer, 1)
	}

	log_window(d, adaptive)
	fb, fb_err := framebuffer.init_ex(size.x, size.y, true)
	if fb_err != .None {
		logs.error(.App, "no framebuffer of %dx%d: %v", size.x, size.y, fb_err)
		return false
	}

	d.fb = fb
	d.scaler = resolution.init(prefs.QUALITIES[.Sharp_30].fps, !options.fixed_size)
	set_quality(d, d.kept.quality)

	d.content.panoramas, _ = catalogue.load_panoramas()
	d.frame.now_ns = sdl3.GetTicksNS()
	if !load_first(d) {
		return false
	}
	defer if kept != "" {
		if now := preferences_now(d); now != d.kept {
			prefs.save(kept, now)
		}
	}

	loop := Loop {
		previous_ns = sdl3.GetTicksNS(),
	}
	for d.running {
		if options.frame_limit > 0 && loop.presented >= options.frame_limit {
			break
		}
		if !frame_step(d, &loop) {
			return false
		}
		free_all(context.temp_allocator)
	}

	logs.info(.App, "window closed after %d frames", loop.presented)
	fmt.printfln(
		"raster-odin: presented %d frames at %dx%d",
		loop.presented,
		d.display.picture.size.x,
		d.display.picture.size.y,
	)
	return true
}
