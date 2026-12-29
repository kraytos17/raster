package window

import "core:strings"
import "core:testing"
import "vendor:sdl3"

@(private = "file")
drop :: proc(d: ^State, path: cstring) {
	event: sdl3.Event
	event.type = .DROP_FILE
	event.drop.data = path
	handle_event(d, event)
}

@(private = "file")
press :: proc(d: ^State, key: sdl3.Keycode) {
	event: sdl3.Event
	event.type = .KEY_DOWN
	event.key.key = key
	handle_event(d, event)
}

@(private = "file")
press_scancode :: proc(d: ^State, key: sdl3.Keycode, scancode: sdl3.Scancode) {
	event: sdl3.Event
	event.type = .KEY_DOWN
	event.key.key = key
	event.key.scancode = scancode
	handle_event(d, event)
}

// While flying, suppression follows the physical key: the key that types R on
// this layout but sits where S sits does not reset the view, and the key that
// flies forward does not reach the sun key it types on another layout.
@(test)
test_flying_keys_match_by_scancode :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	d.flying = true
	press_scancode(d, sdl3.K_R, .S)
	testing.expect(t, !d.dirty, "physical S steers, it does not reset")
	press_scancode(d, sdl3.K_COMMA, .W)
	testing.expect(t, !d.dirty, "physical W steers, it does not aim the sun")
	press_scancode(d, sdl3.K_W, .UNKNOWN)
	testing.expect(t, !d.dirty, "an unmapped scancode is not a steering key")
}

// The turntable keeps going unless the camera is moved, and a resting picture stays
// unless the key changes it.
@(test)
test_keys_only_interrupt_what_they_change :: proc(t: ^testing.T) {
	Case :: struct {
		key:           sdl3.Keycode,
		holds, redraw: bool,
	}
	cases := []Case {
		{sdl3.K_J, false, false},
		{sdl3.K_H, false, false},
		{sdl3.K_U, false, false},
		{sdl3.K_P, false, false},
		{sdl3.K_SPACE, false, false},
		{sdl3.K_TAB, false, false},
		{sdl3.K_LSHIFT, false, false},
		{sdl3.K_G, false, true},
		{sdl3.K_E, false, true},
		// Another frame rate looks the same at rest.
		{sdl3.K_M, false, false},
		{sdl3.K_2, false, true},
		{sdl3.K_UP, true, false}, // the camera moves, which draws by itself
		{sdl3.K_R, true, true},
	}
	d := new(State)
	defer free(d)
	for c in cases {
		d^ = {
			now_ns   = 100,
			input_ns = 1,
		}
		press(d, c.key)
		testing.expectf(t, (d.input_ns == 100) == c.holds, "%v: held %v", c.key, d.input_ns)
		testing.expectf(t, d.dirty == c.redraw, "%v: redraws %v", c.key, d.dirty)
	}

	// A size chosen by hand does not.
	d^ = {
		quality = 2,
	}
	press(d, sdl3.K_M)
	testing.expect(t, d.dirty, "drawn at the size chosen")

	// T starts it without the wait, right after the program started too.
	d^ = {
		now_ns   = 100,
		input_ns = 90,
	}
	press(d, sdl3.K_T)
	testing.expect(t, turntable_due(d), "turns at once")
	press(d, sdl3.K_UP)
	testing.expect(t, !turntable_due(d), "waits for the camera")

	// Escape closes the log before anything else.
	d^ = {
		running = true,
	}
	press(d, sdl3.K_J)
	press(d, sdl3.K_ESCAPE)
	testing.expect(t, d.running && !d.settings.log && !d.dirty, "only the log closed")
}

@(private = "file")
destroy_state :: proc(d: ^State) {
	for path in d.models {
		delete(path)
	}
	delete(d.models)
	cancel_image(d)
}

@(test)
test_dropped_models_are_listed_once_and_wanted :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	defer destroy_state(d)
	d.wanted_model = -1
	append(&d.models, strings.clone("a.glb"))

	drop(d, "/x/B.GLTF")
	testing.expect_value(t, len(d.models), 2)
	testing.expect_value(t, d.wanted_model, 1)
	testing.expect(t, d.dropped, "added by this drop")

	drop(d, "a.glb")
	testing.expect_value(t, len(d.models), 2)
	testing.expect_value(t, d.wanted_model, 0)
	testing.expect(t, !d.dropped, "was there before")
}

@(test)
test_dropped_images_wait_for_the_loader :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	defer destroy_state(d)
	d.wanted_model = -1

	drop(d, "/x/one.png")
	drop(d, "/x/Two.HDR")
	// The last one dropped is the one shown.
	testing.expect_value(t, d.wanted_image.path, "/x/Two.HDR")
	testing.expect(t, d.wanted_image.dropped, "newly asked for")
	testing.expect_value(t, d.toast_length, 0) // no complaint
	testing.expect_value(t, len(d.models), 0)
	testing.expect_value(t, d.wanted_model, -1)
}

@(test)
test_dropping_an_unknown_file_only_says_so :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	defer destroy_state(d)
	d.wanted_model = -1

	drop(d, "/x/notes.txt")
	message := string(d.toast[:d.toast_length])
	testing.expectf(t, strings.contains(message, "notes.txt"), "got %q", message)
	testing.expect(t, !strings.contains(message, "/x/"), "the name, not the path")
	testing.expect_value(t, len(d.models), 0)
	testing.expect_value(t, d.wanted_image.path, "")
	testing.expect_value(t, d.wanted_model, -1)
}
