package window

import "core:math"
import "core:slice"
import "core:strings"
import "src:app/window/content"
import "src:app/window/nav"
import "src:app/window/prefs"
import "src:catalogue"
import "src:logs"
import "vendor:sdl3"

@(private = "file")
DRAG_SPEED :: 0.008 // radians per pixel

@(private = "file")
on_off :: proc(value: bool) -> string {
	return "on" if value else "off"
}

@(private = "file")
step_model :: proc(d: ^State, step: int) {
	if len(d.content.paths) > 1 {
		// From what is coming, so that quick presses add up.
		from := d.content.index
		if wish, wished := d.loading.model.?; wished {
			from = wish.index
		} else if d.loading.loader.thread != nil && d.loading.loader.request.kind == .Model {
			from, _ = slice.linear_search(d.content.paths[:], d.loading.loader.request.path)
		}
		d.loading.model = Model_Wish {
			index = (from + step) %% len(d.content.paths),
		}
	}
}

// Lights the model with the next panorama of the panorama directory, or with
// the studio again after the last.
@(private = "file")
step_panorama :: proc(d: ^State) {
	paths := content.list_panoramas(&d.content.panoramas)
	if len(paths) == 0 {
		toast(d, "no panoramas: run just fetch-showcase")
		return
	}

	// From what is coming, so that quick presses add up.
	current := ""
	if request, found := requested(d, .Panorama); found {
		current = request.path
	} else if panorama, lit := d.content.panorama.?; lit {
		current = panorama.path
	}

	path, _ := content.next_path(paths, current)
	show_panorama(d, path)
}

// Lights the model with a panorama, or with the studio for "".
@(private)
show_panorama :: proc(d: ^State, path: string) {
	if path != "" {
		listed, _ := catalogue.find_panorama(&d.content.panoramas, content.model_name(path))
		want_image(d, .Panorama, path, true, listed.exposure)
		return
	}

	cancel_image(d)
	if _, lit := d.content.panorama.?; lit {
		remove_sky(d)
		toast(d, "studio lighting")
	}
}

// Shows the model in the next bundled material, or in its own again after the last.
@(private = "file")
step_material :: proc(d: ^State) {
	// From what is coming, so that quick presses add up.
	current := d.content.surface.path
	if request, found := requested(d, .Material); found {
		current = request.path
	} else if d.content.failed_surface != "" {
		current = d.content.failed_surface
	}

	path, _ := content.next_path(content.list_materials(), current)
	show_material(d, path)
}

// Shows the model in a bundled material, or in its own for "".
@(private)
show_material :: proc(d: ^State, path: string) {
	delete(d.content.failed_surface)
	d.content.failed_surface = ""
	if path != "" {
		want_image(d, .Material, path, true, 1)
		return
	}

	cancel_image(d)
	remove_surface(d)
	toast(d, "the model's own materials")
}

@(private = "file")
select_view :: proc(d: ^State, view: prefs.View_Mode) {
	d.settings.view = view
	toast(d, "%s", prefs.VIEW_NAMES[view])
}

// The size a view at rest is drawn at, per side.
@(private = "file")
rest_scale :: proc(d: ^State) -> f32 {
	return d.scaler.fixed.? or_else 1
}

@(private = "file")
toggle :: proc(d: ^State, which: prefs.Toggle) {
	d.settings.toggles ~= {which}
	toast(d, "%s %s", prefs.TOGGLES[which].label, on_off(which in d.settings.toggles))
}

// The camera was moved by hand: the turntable waits before it takes over again. What
// does not move the camera leaves it turning.
@(private)
hold_turntable :: proc(d: ^State) {
	d.view.input_ns = d.frame.now_ns
}

// What a key does, apart from choosing a view or switching something on or off.
@(private = "file")
Action :: enum {
	Back,
	Open_List,
	Toggle_Fly,
	Toggle_Help,
	Toggle_Log,
	Cycle_Overlay,
	Next_Model,
	Previous_Model,
	Zoom_In,
	Zoom_Out,
	Reset_View,
	Restore,
	Exposure_Down,
	Exposure_Up,
	Next_Panorama,
	Flip_Image,
	Pause,
	Faster,
	Slower,
	Next_Animation,
	Next_Backdrop,
	Next_Quality,
	Next_Material,
	Next_Variant,
	Sun_Left,
	Sun_Right,
	Sun_Lower,
	Sun_Raise,
	Screenshot,
	Fullscreen,
}

@(private = "file")
Command :: union {
	Action,
	prefs.View_Mode,
	prefs.Toggle,
}

@(private = "file")
Binding :: struct {
	key:     sdl3.Keycode,
	command: Command,
	repeats: bool, // while held
}

@(private = "file", rodata)
BINDINGS := [?]Binding {
	{key = sdl3.K_ESCAPE, command = .Back},
	{key = sdl3.K_RETURN, command = .Open_List},
	{key = sdl3.K_KP_ENTER, command = .Open_List},
	{key = sdl3.K_C, command = .Toggle_Fly},
	{key = sdl3.K_H, command = .Toggle_Help},
	{key = sdl3.K_F1, command = .Toggle_Help},
	{key = sdl3.K_J, command = .Toggle_Log},
	{key = sdl3.K_U, command = .Cycle_Overlay},
	{key = sdl3.K_RIGHT, command = .Next_Model},
	{key = sdl3.K_LEFT, command = .Previous_Model},
	{key = sdl3.K_UP, command = .Zoom_In, repeats = true},
	{key = sdl3.K_DOWN, command = .Zoom_Out, repeats = true},
	{key = sdl3.K_1, command = prefs.View_Mode.Final},
	{key = sdl3.K_2, command = prefs.View_Mode.Clay},
	{key = sdl3.K_3, command = prefs.View_Mode.Albedo},
	{key = sdl3.K_4, command = prefs.View_Mode.Normals},
	{key = sdl3.K_5, command = prefs.View_Mode.Roughness_Metal},
	{key = sdl3.K_6, command = prefs.View_Mode.Wireframe},
	{key = sdl3.K_7, command = prefs.View_Mode.Depth},
	{key = sdl3.K_R, command = .Reset_View},
	{key = sdl3.K_T, command = prefs.Toggle.Turntable},
	{key = sdl3.K_G, command = prefs.Toggle.Floor},
	{key = sdl3.K_K, command = prefs.Toggle.Soft_Shadows},
	{key = sdl3.K_E, command = prefs.Toggle.Environment},
	{key = sdl3.K_O, command = prefs.Toggle.Occlusion},
	{key = sdl3.K_L, command = prefs.Toggle.Bloom},
	{key = sdl3.K_A, command = prefs.Toggle.Antialias},
	{key = sdl3.K_X, command = prefs.Toggle.Supersample},
	{key = sdl3.K_BACKSPACE, command = .Restore},
	{key = sdl3.K_MINUS, command = .Exposure_Down},
	{key = sdl3.K_EQUALS, command = .Exposure_Up},
	{key = sdl3.K_N, command = .Next_Panorama},
	{key = sdl3.K_I, command = .Flip_Image},
	{key = sdl3.K_SPACE, command = .Pause},
	{key = sdl3.K_PAGEUP, command = .Faster},
	{key = sdl3.K_PAGEDOWN, command = .Slower},
	{key = sdl3.K_TAB, command = .Next_Animation},
	{key = sdl3.K_B, command = .Next_Backdrop},
	{key = sdl3.K_M, command = .Next_Quality},
	{key = sdl3.K_Y, command = .Next_Material},
	{key = sdl3.K_V, command = .Next_Variant},
	{key = sdl3.K_LEFTBRACKET, command = .Sun_Left, repeats = true},
	{key = sdl3.K_RIGHTBRACKET, command = .Sun_Right, repeats = true},
	{key = sdl3.K_COMMA, command = .Sun_Lower, repeats = true},
	{key = sdl3.K_PERIOD, command = .Sun_Raise, repeats = true},
	{key = sdl3.K_P, command = .Screenshot},
	{key = sdl3.K_F, command = .Fullscreen},
	{key = sdl3.K_F11, command = .Fullscreen},
}

@(private = "file")
handle_key :: proc(d: ^State, key: sdl3.Keycode, scancode: sdl3.Scancode, repeat: bool) {
	// These steer the free camera; the loop reads them as held keys. Matched by
	// scancode, as the loop reads held keys by scancode: on another keyboard
	// layout the same physical key types a different character.
	if is_flying(d) {
		#partial switch scancode {
		case .W, .A, .S, .D, .Q, .E, .UP, .DOWN:
			return
		}
	}
	for binding in BINDINGS {
		if binding.key == key && (!repeat || binding.repeats) {
			// Drawing anew would throw away the refined picture of a resting view, so
			// only what changes it asks for that.
			if perform(d, binding.command) {
				d.frame.dirty = true
			}
			return
		}
	}
}

// Does what a key asked for. True if the picture has to be drawn anew.
@(private = "file")
perform :: proc(d: ^State, command: Command) -> (redraw: bool) {
	switch which in command {
	case prefs.View_Mode:
		select_view(d, which)
		return true
	case prefs.Toggle:
		return switch_toggle(d, which)
	case Action:
		return act(d, which)
	}
	return false
}

@(private = "file")
switch_toggle :: proc(d: ^State, which: prefs.Toggle) -> (redraw: bool) {
	#partial switch which {
	case .Soft_Shadows:
		d.settings.toggles ~= {which}
		soft := which in d.settings.toggles
		update_shadows(d.content.model, d.tiles, soft)
		toast(d, "%s shadows", "soft" if soft else "hard")
		return true
	case .Turntable:
		toggle(d, which)
		if which in d.settings.toggles {
			// Start turning now rather than after the idle wait.
			d.view.input_ns = 0
		}
		return false
	}
	toggle(d, which)
	return true
}

@(private = "file")
act :: proc(d: ^State, action: Action) -> (redraw: bool) {
	s := &d.settings
	switch action {
	case .Back:
		if s.help {
			s.help = false
		} else if s.log {
			s.log = false
		} else if is_flying(d) {
			set_flying(d, false)
		} else {
			d.running = false
		}
	case .Open_List:
		picker_open(d, .Models)
	case .Toggle_Fly:
		set_flying(d, !is_flying(d))
		toast(d, "free camera %s", on_off(is_flying(d)))
	case .Toggle_Help:
		s.help = !s.help
	case .Toggle_Log:
		s.log = !s.log
	case .Cycle_Overlay:
		s.overlay = cycle(s.overlay)
	case .Next_Model:
		step_model(d, 1)
	case .Previous_Model:
		step_model(d, -1)
	case .Zoom_In, .Zoom_Out:
		nav.orbit_zoom(&d.view.orbit, 1 if action == .Zoom_In else -1)
		hold_turntable(d)
	case .Reset_View:
		reset_view(d)
		return true
	case .Restore:
		return restore(d)
	case .Exposure_Down, .Exposure_Up:
		step_exposure(d, 1.25 if action == .Exposure_Up else 0.8)
	case .Next_Panorama:
		step_panorama(d)
	case .Flip_Image:
		flip_image(d)
	case .Pause:
		animation_pause(d)
	case .Faster:
		animation_speed(d, 1)
	case .Slower:
		animation_speed(d, -1)
	case .Next_Animation:
		return next_animation(d)
	case .Next_Backdrop:
		s.backdrop = cycle(s.backdrop)
		toast(d, "backdrop: %v", s.backdrop)
		return true
	case .Next_Quality:
		before := rest_scale(d)
		set_quality(d, cycle(d.quality))
		toast(d, "quality: %s", prefs.QUALITIES[d.quality].name)
		// A resting view looks the same unless the size chosen by hand changed.
		return d.frame.in_motion || rest_scale(d) != before
	case .Next_Material:
		step_material(d)
	case .Next_Variant:
		return next_variant(d)
	case .Sun_Left, .Sun_Right:
		aim_sun(d, content.SUN_STEP if action == .Sun_Right else -content.SUN_STEP, 0)
	case .Sun_Lower, .Sun_Raise:
		aim_sun(d, 0, content.SUN_STEP if action == .Sun_Raise else -content.SUN_STEP)
	case .Screenshot:
		d.screenshot = true
	case .Fullscreen:
		toggle_fullscreen(d)
	}
	return false
}

// Back to the view the model starts in, the free camera too.
@(private = "file")
reset_view :: proc(d: ^State) {
	nav.orbit_reset(&d.view.orbit)
	hold_turntable(d)
	if flight, aloft := &d.view.flight.?; aloft {
		home := d.view.orbit
		home.pose = home.home
		flight.camera = nav.orbit_camera(home)
	}
}

// Back to the model as its file has it.
@(private = "file")
restore :: proc(d: ^State) -> (redraw: bool) {
	cancel_image(d)
	_, pictured := d.content.picture.?
	_, lit := d.content.panorama.?
	if !pictured && !lit && d.content.surface.material == nil {
		return false
	}

	toast(d, "back to the model as it is")
	remove_surface(d)
	remove_picture(d)
	remove_sky(d)
	return true
}

// Loads the panorama again at another exposure.
@(private = "file")
step_exposure :: proc(d: ^State, factor: f32) {
	panorama, lit := d.content.panorama.?
	if !lit {
		return
	}
	// Presses add up while the last change is still being made. A pending picture or
	// material is not that change, and is left alone.
	if wanted, waiting := d.loading.image.?; waiting && wanted.kind != .Panorama {
		return
	}

	exposure := panorama.exposure
	if request, found := requested(d, .Panorama); found {
		exposure = request.exposure
	}
	want_image(d, .Panorama, panorama.path, false, clamp(exposure * factor, 1.0 / 16, 16))
}

// Reads the last picture the other way: as a panorama, or on the model.
@(private = "file")
flip_image :: proc(d: ^State) {
	if d.content.image_path == "" {
		toast(d, "drop a picture first")
		return
	}

	kind: content.Request_Kind = .Panorama
	if panorama, lit := d.content.panorama.?; lit && panorama.path == d.content.image_path {
		kind = .Picture
	}
	want_image(d, kind, d.content.image_path, true, 1)
}

@(private = "file")
next_animation :: proc(d: ^State) -> (redraw: bool) {
	if d.playback.clips < 2 {
		toast(d, "this model has no other animation")
		return false
	}

	d.playback.clip = (d.playback.clip + 1) % d.playback.clips
	d.playback.time = 0
	toast(d, "animation %d / %d", d.playback.clip + 1, d.playback.clips)
	return true
}

@(private = "file")
next_variant :: proc(d: ^State) -> (redraw: bool) {
	assets := &d.content.model.assets
	count := len(assets.variant_names)
	if count == 0 {
		toast(d, "this model has no material variants")
		return false
	}

	index := (assets.variant_index + 2) % (count + 1) - 1
	assets.variant_index = index
	update_shadows(d.content.model, d.tiles, .Soft_Shadows in d.settings.toggles)
	toast(d, "variant: %s", "default" if index < 0 else assets.variant_names[index])
	return true
}

@(private = "file")
toggle_fullscreen :: proc(d: ^State) {
	// Asked every time: the desktop can change it too.
	full := .FULLSCREEN in sdl3.GetWindowFlags(d.display.window)
	if !sdl3.SetWindowFullscreen(d.display.window, !full) {
		logs.warn(.Window, "fullscreen cannot be changed: %s", sdl3.GetError())
	}
}

@(private = "file")
aim_sun :: proc(d: ^State, turn, lift: int) {
	sky_sun, has_sky := d.content.model.sky_sun.?
	sunless := has_sky && sky_sun.radiance == {}
	if sunless && lift != 0 {
		toast(d, "no sun stands out in this panorama")
		return
	}
	if !aim(d, turn, lift) {
		toast(d, "the sun is as %s as it goes", "high" if lift > 0 else "low")
		return
	}

	d.frame.dirty = true
	if sunless {
		toast(d, "panorama turned %d°", d.content.model.sun_turn)
		return
	}

	update_shadows(d.content.model, d.tiles, .Soft_Shadows in d.settings.toggles)
	toast(d, "sun turned %d°, raised %d°", d.content.model.sun_turn, d.content.model.sun_lift)
}

// Switches to `path`, adding it to the list unless it is there already.
@(private = "file")
open_path :: proc(d: ^State, path: string) {
	lower := strings.to_lower(path, context.temp_allocator)
	if content.is_image(lower) {
		want_image(d, .Image, path, true, 1)
		return
	}
	if !strings.has_suffix(lower, ".glb") && !strings.has_suffix(lower, ".gltf") {
		name := path[strings.last_index_byte(path, '/') + 1:]
		toast(d, "cannot open %s: drop .glb, .gltf, .hdr, .png, .jpg, .webp or .tga", name)
		return
	}
	for model, i in d.content.paths {
		if model == path {
			// Dropping the model already on its way again keeps its flag: if
			// it cannot load, it leaves the list.
			want_model(d, i)
			return
		}
	}

	append(&d.content.paths, strings.clone(path))
	d.loading.model = Model_Wish{len(d.content.paths) - 1, true}
}

// Asks for a model in the list, keeping whether it was added for this wish.
@(private)
want_model :: proc(d: ^State, index: int) {
	wish, wished := d.loading.model.?
	d.loading.model = Model_Wish{index, wished && wish.index == index && wish.dropped}
}

@(private)
handle_event :: proc(d: ^State, event: sdl3.Event) {
	if picker_event(d, event) || timeline_event(d, event) {
		return
	}
	#partial switch event.type {
	case .QUIT:
		logs.info(.App, "asked to close by the desktop or a signal")
		d.running = false
		return
	case .KEY_DOWN:
		if !event.key.repeat {
			logs.debug(.Input, "key %s", sdl3.GetKeyName(event.key.key))
		}
		key := event.key.key
		if event.key.mod & sdl3.KMOD_SHIFT != {} && (key == sdl3.K_LEFT || key == sdl3.K_RIGHT) {
			animation_step(d, 1 if key == sdl3.K_RIGHT else -1)
		} else {
			handle_key(d, key, event.key.scancode, event.key.repeat)
		}
	case .MOUSE_MOTION:
		motion := event.motion
		if flight, aloft := &d.view.flight.?; aloft {
			nav.fly_look(&flight.camera, motion.xrel, motion.yrel)
			flight.looked = true
			hold_turntable(d)
		} else if .LEFT in motion.state {
			nav.orbit_drag(&d.view.orbit, motion.xrel * DRAG_SPEED, motion.yrel * DRAG_SPEED)
			hold_turntable(d)
		} else if .RIGHT in motion.state || .MIDDLE in motion.state {
			// Motion is in logical units, not framebuffer pixels.
			window_width, window_height: i32
			sdl3.GetWindowSize(d.display.window, &window_width, &window_height)
			height := f32(max(window_height, 1))
			nav.orbit_pan(&d.view.orbit, motion.xrel / height, motion.yrel / height)
			hold_turntable(d)
		}
	case .MOUSE_BUTTON_DOWN:
		logs.trace(.Input, "button %d down", event.button.button)
		if !is_flying(d) {
			nav.orbit_grab(&d.view.orbit)
			if event.button.button == sdl3.BUTTON_LEFT && event.button.clicks == 2 {
				focus_at(d, event.button.x, event.button.y)
			}
		}
		hold_turntable(d)
	case .MOUSE_WHEEL:
		logs.trace(.Input, "wheel %.2f", event.wheel.y)
		if math.is_nan(event.wheel.y) {
			return
		}
		if is_flying(d) {
			d.view.fly_speed = nav.fly_speed(d.view.fly_speed, event.wheel.y)
			toast(d, "flying speed ×%.2f", d.view.fly_speed)
		} else {
			nav.orbit_zoom(&d.view.orbit, event.wheel.y)
			hold_turntable(d)
		}
	case .DROP_FILE:
		logs.info(.Input, "dropped %q", event.drop.data)
		open_path(d, string(event.drop.data))
	}
}

// Orbits around what is under the pointer from now on, or around the whole model again
// if that is nothing.
@(private)
focus_at :: proc(d: ^State, x, y: f32) {
	size := [2]f32{f32(d.fb.width), f32(d.fb.height)}
	if size.x <= 0 || size.y <= 0 {
		return
	}

	at := pointer_pixels(d, x, y) / size
	assets := &d.content.model.assets
	point, depth, found := nav.surface_at(
		assets.submeshes[:],
		assets.variant_index,
		nav.orbit_camera(d.view.orbit),
		size.x / size.y,
		at,
	)
	if found {
		nav.orbit_focus(&d.view.orbit, point, depth)
		toast(d, "turning around this point, R for all of it")
	} else if d.view.orbit.focused {
		nav.orbit_unfocus(&d.view.orbit)
		toast(d, "turning around the model")
	}
}
