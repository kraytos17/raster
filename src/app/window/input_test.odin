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
