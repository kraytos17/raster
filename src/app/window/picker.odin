package window

// A list to choose a model, a panorama or a material from: typing filters it, the
// arrows, the wheel or the pointer select. It takes the keys while it is open; the
// view beside it can still be turned with the mouse.

import "core:slice"
import "core:strings"
import "src:app/window/content"
import "src:app/window/ui"
import "src:catalogue"
import "src:logs"
import "vendor:sdl3"

@(private)
Picker_Kind :: enum {
	Models,
	Panoramas,
	Materials,
}

@(private = "file", rodata)
KIND_TITLES := [Picker_Kind]string {
	.Models    = "Models",
	.Panoramas = "Panoramas",
	.Materials = "Materials",
}


// The list and what it lists now.
@(private)
Picker :: struct {
	using list: ui.List,
	kind:       Picker_Kind,
}

@(private)
picker_open :: proc(d: ^State, kind: Picker_Kind) {
	d.picker.open, d.picker.pressed = true, false
	d.settings.help = false
	if is_flying(d) {
		capture_mouse(d, false)
	}

	if !sdl3.StartTextInput(d.display.window) {
		logs.warn(.Input, "letters cannot be typed, the list has no filter: %s", sdl3.GetError())
	}
	list_entries(d, kind)
}

@(private)
picker_close :: proc(d: ^State) {
	d.picker.open, d.picker.pressed = false, false
	d.picker.changes += 1
	_ = sdl3.StopTextInput(d.display.window)
	if is_flying(d) {
		capture_mouse(d, true)
	}
}

// Everything of a kind, with what is shown now selected.
@(private)
list_entries :: proc(d: ^State, kind: Picker_Kind) {
	picker := &d.picker
	ui.list_clear(picker)
	picker.kind = kind
	switch kind {
	case .Models:
		for path in d.content.paths {
			append(&picker.entries, model_pick(d, path))
		}
		picker.current = d.content.index
	case .Panoramas:
		append(&picker.entries, ui.Entry{name = "Studio", note = "No panorama"})
		for path in content.list_panoramas(&d.content.panoramas) {
			owned := strings.clone(path)
			listed, _ := catalogue.find_panorama(&d.content.panoramas, content.model_name(owned))
			append(
				&picker.entries,
				ui.Entry{path = owned, name = content.model_name(owned), note = listed.note},
			)
		}
		panorama, _ := d.content.panorama.?
		picker.current = find_path(picker, panorama.path)
	case .Materials:
		append(&picker.entries, ui.Entry{name = "The model's own"})
		for path in content.list_materials() {
			owned := strings.clone(path)
			append(&picker.entries, ui.Entry{path = owned, name = content.model_name(owned)})
		}
		picker.current = find_path(picker, d.content.surface.path)
	}

	ui.list_filter(picker)
	for row, i in picker.rows {
		if row.entry >= 0 && row.entry == picker.current {
			picker.selected = i
		}
	}
	logs.debug(.Input, "list of %d %s", len(picker.entries), KIND_TITLES[kind])
}

@(private = "file")
model_pick :: proc(d: ^State, path: string) -> ui.Entry {
	owned := strings.clone(path)
	name := content.model_name(owned)
	entry, listed := catalogue.find(&d.content.listing, name)
	if !listed {
		return {path = owned, name = name, section = "Other"}
	}
	return {
		path = owned,
		name = name,
		note = entry.note,
		detail = entry.triangles,
		section = d.content.listing.sections[entry.section].title,
	}
}

@(private = "file")
find_path :: proc(picker: ^Picker, path: string) -> int {
	for entry, i in picker.entries {
		if entry.path == path {
			return i
		}
	}
	return -1
}

// Shows the selected entry and closes the list; without one it stays.
@(private = "file")
choose :: proc(d: ^State) {
	picker := &d.picker
	if picker.selected < 0 {
		return
	}

	index := picker.rows[picker.selected].entry
	entry := picker.entries[index]
	logs.debug(.Input, "chose %q from the list", entry.name)
	picker_close(d)
	switch picker.kind {
	case .Models:
		// The list of models can have changed since.
		at, found := slice.linear_search(d.content.paths[:], entry.path)
		loading := d.loading.loader.thread != nil && d.loading.loader.request.kind == .Model
		_, wished := d.loading.model.?
		if found && (at != d.content.index || loading || wished) {
			want_model(d, at)
		}
	case .Panoramas:
		show_panorama(d, entry.path)
	case .Materials:
		show_material(d, entry.path)
	}
}

// Takes what is meant for the open list. False leaves the event to the view.
@(private)
picker_event :: proc(d: ^State, event: sdl3.Event) -> bool {
	picker := &d.picker
	density := sdl3.GetWindowPixelDensity(d.display.window)
	switch ui.list_event(&picker.list, event, density if density > 0 else 1, is_flying(d)) {
	case .Pass:
		return false
	case .Taken:
	case .Chosen:
		choose(d)
		// Until it is let go, the button is not the view's either.
		if event.type == .MOUSE_BUTTON_DOWN {
			picker.pressed = true
		}
	case .Closed:
		picker_close(d)
	case .Next_Tab:
		list_entries(d, cycle(picker.kind))
	case .Previous_Tab:
		list_entries(d, cycle(picker.kind, -1))
	}
	return true
}

@(private)
draw_picker :: proc(canvas: ^ui.Canvas, d: ^State) {
	titles := slice.enumerated_array(&KIND_TITLES)
	ui.draw_list(canvas, &d.picker.list, titles, int(d.picker.kind))
}

// A place in the window, which events give in its own units, in pixels.
@(private)
pointer_pixels :: proc(d: ^State, x, y: f32) -> [2]f32 {
	density := sdl3.GetWindowPixelDensity(d.display.window)
	return {x, y} * (density if density > 0 else 1)
}
