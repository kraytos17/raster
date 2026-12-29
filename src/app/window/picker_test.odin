package window

import "core:strings"
import "core:testing"
import "src:app/window/ui"
import "vendor:sdl3"

@(private = "file")
press :: proc(d: ^State, key: sdl3.Keycode) {
	event: sdl3.Event
	event.type = .KEY_DOWN
	event.key.key = key
	handle_event(d, event)
}

@(private = "file")
type_text :: proc(d: ^State, text: cstring) {
	event: sdl3.Event
	event.type = .TEXT_INPUT
	event.text.text = text
	handle_event(d, event)
}

// Three models that no list knows, the second one shown.
@(private = "file")
open_list :: proc() -> ^State {
	d := new(State)
	for path in ([]string{"m/Red Duck.glb", "m/Lamp.glb", "m/Blue Duck.glb"}) {
		append(&d.content.paths, strings.clone(path))
	}
	d.content.index, d.running = 1, true
	press(d, sdl3.K_RETURN)
	return d
}

@(private = "file")
close_list :: proc(d: ^State) {
	ui.list_destroy(&d.picker.list)
	for path in d.content.paths {
		delete(path)
	}
	delete(d.content.paths)
	cancel_image(d)
	free(d)
}

@(private = "file")
selected :: proc(d: ^State) -> string {
	picker := &d.picker
	if picker.selected < 0 {
		return ""
	}
	return picker.entries[picker.rows[picker.selected].entry].name
}

@(test)
test_picker_starts_at_what_is_shown_and_stops_at_the_ends :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	testing.expect_value(t, selected(d), "Lamp")
	press(d, sdl3.K_UP)
	testing.expect_value(t, selected(d), "Red Duck")
	// Over it is only the heading.
	press(d, sdl3.K_UP)
	testing.expect_value(t, selected(d), "Red Duck")
	press(d, sdl3.K_END)
	testing.expect_value(t, selected(d), "Blue Duck")
	press(d, sdl3.K_DOWN)
	testing.expect_value(t, selected(d), "Blue Duck")
}

@(test)
test_picker_filters_by_every_word_and_loads_the_choice :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	type_text(d, "DUCK bl")
	testing.expect_value(t, selected(d), "Blue Duck")
	testing.expect_value(t, d.running, true) // letters are no commands here
	press(d, sdl3.K_BACKSPACE)
	press(d, sdl3.K_BACKSPACE)
	testing.expect_value(t, selected(d), "Red Duck")

	type_text(d, "zz")
	testing.expect_value(t, selected(d), "")
	press(d, sdl3.K_RETURN)
	testing.expect(t, d.picker.open && d.loading.model == nil, "nothing to choose")
	press(d, sdl3.K_BACKSPACE)
	press(d, sdl3.K_BACKSPACE)
	press(d, sdl3.K_DOWN)
	press(d, sdl3.K_RETURN)
	testing.expect(t, !d.picker.open, "closed")
	testing.expect_value(t, d.loading.model.?.index, 2)
}

@(test)
test_picker_leaves_things_as_they_are :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	press(d, sdl3.K_ESCAPE)
	testing.expect(t, !d.picker.open && d.running, "only the list closed")

	// Choosing the model that is shown does not load it again.
	press(d, sdl3.K_RETURN)
	press(d, sdl3.K_RETURN)
	testing.expect(t, !d.picker.open && d.loading.model == nil, "nothing to load")
	testing.expect(t, !d.frame.dirty && d.view.input_ns == 0, "the view goes on")
}

@(test)
test_picker_takes_clicks_on_its_rows_only :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	// As if drawn: a heading and three rows of ten pixels.
	d.picker.area = {0, 0, 100, 100}
	d.picker.list_top, d.picker.row_height, d.picker.visible, d.picker.first = 40, 10, 6, 0
	click :: proc(d: ^State, x, y: f32) {
		event: sdl3.Event
		event.type = .MOUSE_BUTTON_DOWN
		event.button.button = sdl3.BUTTON_LEFT
		event.button.x, event.button.y = x, y
		handle_event(d, event)
	}

	release :: proc(d: ^State) {
		event: sdl3.Event
		event.type = .MOUSE_BUTTON_UP
		handle_event(d, event)
	}

	d.frame.now_ns = 7
	click(d, 50, 45) // the heading
	testing.expect(t, d.picker.open && d.picker.pressed && d.view.input_ns == 0, "nothing chosen")
	release(d)
	click(d, 200, 45)
	testing.expect(t, d.picker.open && d.view.input_ns == 7, "the view was grabbed")
	click(d, 50, 75)
	testing.expect(t, !d.picker.open, "chosen")
	testing.expect_value(t, d.loading.model.?.index, 2)
}

// The rest of a click that chose something does not turn the view.
@(test)
test_picker_keeps_its_click_to_the_end :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	d.picker.pressed, d.picker.open = true, false
	drag: sdl3.Event
	drag.type = .MOUSE_MOTION
	drag.motion.state = {.LEFT}
	drag.motion.xrel = 10
	handle_event(d, drag)
	testing.expect_value(t, d.view.orbit.goal.yaw, 0)

	release: sdl3.Event
	release.type = .MOUSE_BUTTON_UP
	handle_event(d, release)
	handle_event(d, drag)
	testing.expect(t, d.view.orbit.goal.yaw != 0, "the next drag turns it")
}

@(test)
test_picker_ignores_enter_held_from_opening :: proc(t: ^testing.T) {
	d := open_list()
	defer close_list(d)
	event: sdl3.Event
	event.type = .KEY_DOWN
	event.key.key = sdl3.K_RETURN
	event.key.repeat = true
	handle_event(d, event)
	testing.expect(t, d.picker.open, "still open")
}
