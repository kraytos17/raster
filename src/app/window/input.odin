package window

import "core:math"
import "core:slice"
import "core:strings"
import "src:backdrop"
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
	if len(d.models) > 1 {
		// From what is coming, so that quick presses add up.
		from := d.index
		if d.wanted_model >= 0 {
			from = d.wanted_model
		} else if d.loader.thread != nil && d.loader.request.kind == .Model {
			from, _ = slice.linear_search(d.models[:], d.loader.request.path)
		}

		d.wanted_model = (from + step) %% len(d.models)
		d.dropped = false
	}
}

// Lights the model with the next panorama of the panorama directory, or with
// the studio again after the last.
@(private = "file")
step_panorama :: proc(d: ^State) {
	paths := list_panoramas(&d.panoramas)
	if len(paths) == 0 {
		toast(d, "no panoramas: run just fetch-showcase")
		return
	}

	// From what is coming, so that quick presses add up.
	current := d.sky_path if d.has_sky else ""
	if d.wanted_image.kind == .Panorama && d.wanted_image.path != "" {
		current = d.wanted_image.path
	} else if d.loader.thread != nil && d.loader.request.kind == .Panorama {
		current = d.loader.request.path
	}

	path, _ := next_path(paths, current)
	show_panorama(d, path)
}

// Lights the model with a panorama, or with the studio for "".
@(private)
show_panorama :: proc(d: ^State, path: string) {
	if path != "" {
		listed, _ := catalogue.find_panorama(&d.panoramas, model_name(path))
		want_image(d, .Panorama, path, true, listed.exposure)
		return
	}

	cancel_image(d)
	if d.has_sky {
		remove_sky(d)
		toast(d, "studio lighting")
	}
}

// Shows the model in the next bundled material, or in its own again after the last.
@(private = "file")
step_material :: proc(d: ^State) {
	// From what is coming, so that quick presses add up.
	current := d.surface_path
	if d.wanted_image.kind == .Material && d.wanted_image.path != "" {
		current = d.wanted_image.path
	} else if d.loader.thread != nil && d.loader.request.kind == .Material {
		current = d.loader.request.path
	} else if d.failed_surface != "" {
		current = d.failed_surface
	}

	path, _ := next_path(list_materials(), current)
	show_material(d, path)
}

// Shows the model in a bundled material, or in its own for "".
@(private)
show_material :: proc(d: ^State, path: string) {
	delete(d.failed_surface)
	d.failed_surface = ""
	if path != "" {
		want_image(d, .Material, path, true, 1)
		return
	}

	cancel_image(d)
	remove_surface(d)
	toast(d, "the model's own materials")
}

@(private = "file")
select_view :: proc(d: ^State, view: View_Mode) {
	d.settings.view = view
	toast(d, "%s", VIEW_NAMES[view])
}

// The size a view at rest is drawn at, per side.
@(private = "file")
rest_scale :: proc(d: ^State) -> f32 {
	return d.scaler.fixed if d.scaler.fixed != 0 else 1
}

@(private = "file")
toggle :: proc(d: ^State, value: ^bool, name: string) {
	value^ = !value^
	toast(d, "%s %s", name, on_off(value^))
}

// The camera was moved by hand: the turntable waits before it takes over again. What
// does not move the camera leaves it turning.
@(private)
hold_turntable :: proc(d: ^State) {
	d.input_ns = d.now_ns
}

// Keys that leave the picture as it is return early: drawing it anew would throw away
// the refined one of a resting view.
@(private = "file")
handle_key :: proc(d: ^State, key: sdl3.Keycode, scancode: sdl3.Scancode) {
	s := &d.settings
	// These steer the free camera; the loop reads them as held keys. Matched by
	// scancode, as the loop reads held keys by scancode: on another keyboard
	// layout the same physical key types a different character.
	if d.flying {
		#partial switch scancode {
		case .W, .A, .S, .D, .Q, .E, .UP, .DOWN:
			return
		}
	}
	switch key {
	case sdl3.K_ESCAPE:
		if s.help {
			s.help = false
		} else if s.log {
			s.log = false
		} else if d.flying {
			set_flying(d, false)
		} else {
			d.running = false
		}
		return
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		picker_open(d, .Models)
		return
	case sdl3.K_C:
		set_flying(d, !d.flying)
		toast(d, "free camera %s", on_off(d.flying))
		return
	case sdl3.K_H, sdl3.K_F1:
		s.help = !s.help
		return
	case sdl3.K_J:
		s.log = !s.log
		return
	case sdl3.K_U:
		s.overlay = Overlay((int(s.overlay) + 1) % len(Overlay))
		return
	case sdl3.K_RIGHT:
		step_model(d, 1)
		return
	case sdl3.K_LEFT:
		step_model(d, -1)
		return
	case sdl3.K_UP, sdl3.K_DOWN:
		orbit_zoom(&d.orbit, 1 if key == sdl3.K_UP else -1)
		hold_turntable(d)
		return
	case sdl3.K_1 ..= sdl3.K_7:
		select_view(d, View_Mode(key - sdl3.K_1))
	case sdl3.K_R:
		orbit_reset(&d.orbit)
		hold_turntable(d)
		if d.flying {
			home := d.orbit
			home.pose = home.home
			d.free_camera = orbit_camera(home)
		}
	case sdl3.K_T:
		toggle(d, &s.turntable, "turntable")
		if s.turntable {
			// Start turning now rather than after the idle wait.
			d.input_ns = 0
		}
		return
	case sdl3.K_BACKSPACE:
		cancel_image(d)
		if !d.has_picture && !d.has_sky && d.surface == nil {
			return
		}

		toast(d, "back to the model as it is")
		remove_surface(d)
		if d.has_picture {
			remove_picture(d)
		}
		if d.has_sky {
			remove_sky(d)
		}
	case sdl3.K_MINUS, sdl3.K_EQUALS:
		if !d.has_sky {
			return
		}
		// Presses add up while the last change is still being made. A pending
		// picture or material is not that change, and is left alone.
		if d.wanted_image.path != "" && d.wanted_image.kind != .Panorama {
			return
		}

		exposure := d.wanted_image.exposure if d.wanted_image.path != "" else d.exposure
		if d.wanted_image.path == "" &&
		   d.loader.thread != nil &&
		   d.loader.request.kind == .Panorama {
			exposure = d.loader.request.exposure
		}

		exposure *= 1.25 if key == sdl3.K_EQUALS else 0.8
		want_image(d, .Panorama, d.sky_path, false, clamp(exposure, 1.0 / 16, 16))
		return
	case sdl3.K_N:
		step_panorama(d)
		return
	case sdl3.K_I:
		if d.image_path == "" {
			toast(d, "drop a picture first")
			return
		}

		kind: Request_Kind = .Panorama
		if d.has_sky && d.sky_path == d.image_path {
			kind = .Picture
		}

		want_image(d, kind, d.image_path, true, 1)
		return
	case sdl3.K_SPACE:
		animation_pause(d)
		return
	case sdl3.K_PAGEUP:
		animation_speed(d, 1)
		return
	case sdl3.K_PAGEDOWN:
		animation_speed(d, -1)
		return
	case sdl3.K_TAB:
		if d.anim_count < 2 {
			toast(d, "this model has no other animation")
			return
		}

		d.anim_index = (d.anim_index + 1) % d.anim_count
		d.anim_time = 0
		toast(d, "animation %d / %d", d.anim_index + 1, d.anim_count)
	case sdl3.K_B:
		s.backdrop = backdrop.Style((int(s.backdrop) + 1) % len(backdrop.Style))
		toast(d, "backdrop: %v", s.backdrop)
	case sdl3.K_G:
		toggle(d, &s.floor, "floor")
	case sdl3.K_K:
		s.soft_shadows = !s.soft_shadows
		update_shadows(d.model, d.tiles, s.soft_shadows)
		toast(d, "%s shadows", "soft" if s.soft_shadows else "hard")
	case sdl3.K_E:
		toggle(d, &s.environment, "environment lighting")
	case sdl3.K_O:
		toggle(d, &s.occlusion, "ambient occlusion")
	case sdl3.K_L:
		toggle(d, &s.bloom, "bloom")
	case sdl3.K_A:
		toggle(d, &s.antialias, "anti-aliasing")
	case sdl3.K_M:
		before := rest_scale(d)
		set_quality(d, (d.quality + 1) % len(QUALITIES))
		toast(d, "quality: %s", QUALITIES[d.quality].name)
		// A resting view looks the same unless the size chosen by hand changed.
		if !d.in_motion && rest_scale(d) == before {
			return
		}
	case sdl3.K_Y:
		step_material(d)
		return
	case sdl3.K_X:
		toggle(d, &s.supersample, "4x supersampling at rest")
	case sdl3.K_V:
		count := len(d.model.assets.variant_names)
		if count == 0 {
			toast(d, "this model has no material variants")
			return
		}

		index := (d.model.assets.variant_index + 2) % (count + 1) - 1
		d.model.assets.variant_index = index
		update_shadows(d.model, d.tiles, s.soft_shadows)
		toast(d, "variant: %s", "default" if index < 0 else d.model.assets.variant_names[index])
	case sdl3.K_LEFTBRACKET, sdl3.K_RIGHTBRACKET:
		aim_sun(d, SUN_STEP if key == sdl3.K_RIGHTBRACKET else -SUN_STEP, 0)
		return
	case sdl3.K_COMMA, sdl3.K_PERIOD:
		aim_sun(d, 0, SUN_STEP if key == sdl3.K_PERIOD else -SUN_STEP)
		return
	case sdl3.K_P:
		d.screenshot = true
		return
	case sdl3.K_F, sdl3.K_F11:
		// Asked every time: the desktop can change it too.
		full := .FULLSCREEN in sdl3.GetWindowFlags(d.window)
		if !sdl3.SetWindowFullscreen(d.window, !full) {
			logs.warn(.Window, "fullscreen cannot be changed: %s", sdl3.GetError())
		}
		return
	case:
		return
	}
	d.dirty = true
}

@(private = "file")
aim_sun :: proc(d: ^State, turn, lift: int) {
	sky_sun, has_sky := d.model.sky_sun.?
	sunless := has_sky && sky_sun.radiance == {}
	if sunless && lift != 0 {
		toast(d, "no sun stands out in this panorama")
		return
	}
	if !aim(d, turn, lift) {
		toast(d, "the sun is as %s as it goes", "high" if lift > 0 else "low")
		return
	}

	d.dirty = true
	if sunless {
		toast(d, "panorama turned %d°", d.model.sun_turn)
		return
	}

	update_shadows(d.model, d.tiles, d.settings.soft_shadows)
	toast(d, "sun turned %d°, raised %d°", d.model.sun_turn, d.model.sun_lift)
}

// Keys that repeat while held.
@(private = "file")
repeats :: proc(key: sdl3.Keycode) -> bool {
	switch key {
	case sdl3.K_UP,
	     sdl3.K_DOWN,
	     sdl3.K_LEFTBRACKET,
	     sdl3.K_RIGHTBRACKET,
	     sdl3.K_COMMA,
	     sdl3.K_PERIOD:
		return true
	}
	return false
}

// Switches to `path`, adding it to the list unless it is there already.
@(private = "file")
open_path :: proc(d: ^State, path: string) {
	lower := strings.to_lower(path, context.temp_allocator)
	if is_image(lower) {
		want_image(d, .Image, path, true, 1)
		return
	}
	if !strings.has_suffix(lower, ".glb") && !strings.has_suffix(lower, ".gltf") {
		name := path[strings.last_index_byte(path, '/') + 1:]
		toast(d, "cannot open %s: drop .glb, .gltf, .hdr, .png, .jpg, .webp or .tga", name)
		return
	}
	for model, i in d.models {
		if model == path {
			// Dropping the model already on its way again keeps its flag: if
			// it cannot load, it leaves the list.
			if d.wanted_model != i {
				d.dropped = false
			}
			d.wanted_model = i
			return
		}
	}

	append(&d.models, strings.clone(path))
	d.wanted_model = len(d.models) - 1
	d.dropped = true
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
		} else if !event.key.repeat || repeats(key) {
			handle_key(d, key, event.key.scancode)
		}
	case .MOUSE_MOTION:
		motion := event.motion
		if d.flying {
			fly_look(&d.free_camera, motion.xrel, motion.yrel)
			d.looked = true
			hold_turntable(d)
		} else if .LEFT in motion.state {
			orbit_drag(&d.orbit, motion.xrel * DRAG_SPEED, motion.yrel * DRAG_SPEED)
			hold_turntable(d)
		} else if .RIGHT in motion.state || .MIDDLE in motion.state {
			// Motion is in logical units, not framebuffer pixels.
			window_width, window_height: i32
			sdl3.GetWindowSize(d.window, &window_width, &window_height)
			height := f32(max(window_height, 1))
			orbit_pan(&d.orbit, motion.xrel / height, motion.yrel / height)
			hold_turntable(d)
		}
	case .MOUSE_BUTTON_DOWN:
		logs.trace(.Input, "button %d down", event.button.button)
		if !d.flying {
			orbit_grab(&d.orbit)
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
		if d.flying {
			d.fly_speed = fly_speed(d.fly_speed, event.wheel.y)
			toast(d, "flying speed ×%.2f", d.fly_speed)
		} else {
			orbit_zoom(&d.orbit, event.wheel.y)
			hold_turntable(d)
		}
	case .DROP_FILE:
		logs.info(.Input, "dropped %q", event.drop.data)
		open_path(d, string(event.drop.data))
	}
}
