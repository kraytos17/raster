package window

// A list to choose a model, a panorama or a material from: typing filters it, the
// arrows, the wheel or the pointer select. It takes the keys while it is open; the
// view beside it can still be turned with the mouse.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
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

@(private)
Pick :: struct {
	path:                        string, // owned; "" for none, or as the model has it
	name, note, detail, section: string, // of the path, the lists or constant
}

// A line of the list: an entry, or the heading over the ones that follow.
@(private)
Picker_Row :: struct {
	entry:   int, // -1 for a heading
	heading: string,
}

@(private)
Picker :: struct {
	open:          bool,
	pressed:       bool, // a mouse button went down on the list and is still held
	kind:          Picker_Kind,
	entries:       [dynamic]Pick,
	rows:          [dynamic]Picker_Row, // what the filter leaves
	filter:        [48]u8,
	filter_length: int,
	selected:      int, // of rows; -1 if there is nothing to select
	first:         int, // row at the top
	reveal:        bool, // the selected row has to be scrolled into view
	current:       int, // the entry that is shown now
	changes:       int, // for the overlay to notice them
	// Where it was last drawn, in pixels.
	area:          [4]f32, // x, y, width and height
	list_top:      f32,
	row_height:    f32,
	visible:       int, // rows
}

@(private)
picker_destroy :: proc(picker: ^Picker) {
	clear_entries(picker)
	delete(picker.entries)
	delete(picker.rows)
}

@(private = "file")
clear_entries :: proc(picker: ^Picker) {
	for entry in picker.entries {
		delete(entry.path)
	}
	clear(&picker.entries)
}

@(private)
picker_open :: proc(d: ^State, kind: Picker_Kind) {
	d.picker.open, d.picker.pressed = true, false
	d.settings.help = false
	if d.flying {
		capture_mouse(d, false)
	}

	if !sdl3.StartTextInput(d.window) {
		logs.warn(.Input, "letters cannot be typed, the list has no filter: %s", sdl3.GetError())
	}
	list_entries(d, kind)
}

@(private)
picker_close :: proc(d: ^State) {
	d.picker.open, d.picker.pressed = false, false
	d.picker.changes += 1
	_ = sdl3.StopTextInput(d.window)
	if d.flying {
		capture_mouse(d, true)
	}
}

// Everything of a kind, with what is shown now selected.
@(private = "file")
list_entries :: proc(d: ^State, kind: Picker_Kind) {
	picker := &d.picker
	clear_entries(picker)
	picker.kind, picker.filter_length = kind, 0
	switch kind {
	case .Models:
		for path in d.models {
			append(&picker.entries, model_pick(d, path))
		}
		picker.current = d.index
	case .Panoramas:
		append(&picker.entries, Pick{name = "Studio", note = "No panorama"})
		for path in list_panoramas(&d.panoramas) {
			owned := strings.clone(path)
			listed, _ := catalogue.find_panorama(&d.panoramas, model_name(owned))
			append(
				&picker.entries,
				Pick{path = owned, name = model_name(owned), note = listed.note},
			)
		}
		picker.current = find_path(picker, d.sky_path)
	case .Materials:
		append(&picker.entries, Pick{name = "The model's own"})
		for path in list_materials() {
			owned := strings.clone(path)
			append(&picker.entries, Pick{path = owned, name = model_name(owned)})
		}
		picker.current = find_path(picker, d.surface_path)
	}

	picker_filter(picker)
	for row, i in picker.rows {
		if row.entry >= 0 && row.entry == picker.current {
			picker.selected = i
		}
	}
	logs.debug(.Input, "list of %d %s", len(picker.entries), KIND_TITLES[kind])
}

@(private = "file")
model_pick :: proc(d: ^State, path: string) -> Pick {
	owned := strings.clone(path)
	name := model_name(owned)
	entry, listed := catalogue.find(&d.catalogue, name)
	if !listed {
		return {path = owned, name = name, section = "Other"}
	}
	return {
		path = owned,
		name = name,
		note = entry.note,
		detail = entry.triangles,
		section = d.catalogue.sections[entry.section].title,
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

// Keeps the entries that have every word of the filter in their name, note or section,
// and selects the first.
@(private)
picker_filter :: proc(picker: ^Picker) {
	clear(&picker.rows)
	filter := string(picker.filter[:picker.filter_length])
	words := strings.fields(
		strings.to_lower(filter, context.temp_allocator),
		context.temp_allocator,
	)

	section := ""
	picker.selected = -1
	entries: for entry, i in picker.entries {
		text := strings.to_lower(
			strings.concatenate(
				{entry.name, "\n", entry.note, "\n", entry.section},
				context.temp_allocator,
			),
			context.temp_allocator,
		)
		for word in words {
			if !strings.contains(text, word) {
				continue entries
			}
		}
		if entry.section != section {
			section = entry.section
			append(&picker.rows, Picker_Row{-1, section})
		}
		if picker.selected < 0 {
			picker.selected = len(picker.rows)
		}
		append(&picker.rows, Picker_Row{entry = i})
	}

	picker.first, picker.reveal = 0, true
	picker.changes += 1
}

// Moves the selection by `step` entries, over headings, and stops at both ends.
@(private)
picker_move :: proc(picker: ^Picker, step: int) {
	left := abs(step)
	direction := 1 if step > 0 else -1
	for at := picker.selected + direction; left > 0; at += direction {
		if at < 0 || at >= len(picker.rows) {
			break
		}
		if picker.rows[at].entry >= 0 {
			picker.selected = at
			left -= 1
		}
	}

	picker.reveal = true
	picker.changes += 1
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
		at, found := slice.linear_search(d.models[:], entry.path)
		loading := d.loader.thread != nil && d.loader.request.kind == .Model
		if found && (at != d.index || loading || d.wanted_model >= 0) {
			if d.wanted_model != at {
				d.dropped = false
			}
			d.wanted_model = at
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
	// A click that began on the list ends there, also if it closed it.
	if picker.pressed {
		#partial switch event.type {
		case .MOUSE_BUTTON_UP:
			picker.pressed = false
			return true
		case .MOUSE_MOTION, .MOUSE_BUTTON_DOWN:
			return true
		}
	}
	if !picker.open {
		return false
	}
	#partial switch event.type {
	case .KEY_DOWN:
		// Enter still held from opening the list chooses nothing.
		if !event.key.repeat || repeats_in_list(event.key.key) {
			picker_key(d, event.key.key)
		}
		return true
	case .TEXT_INPUT:
		for letter in string(event.text.text) {
			bytes, size := utf8.encode_rune(letter)
			if letter >= ' ' && picker.filter_length + size <= len(picker.filter) {
				copy(picker.filter[picker.filter_length:], bytes[:size])
				picker.filter_length += size
			}
		}
		picker_filter(picker)
		return true
	case .MOUSE_MOTION:
		// Not over the list, a drag that began elsewhere goes on.
		if event.motion.state != {} {
			return d.flying
		}
		if row, over := row_at(d, event.motion.x, event.motion.y); over {
			if row >= 0 && row != picker.selected {
				picker.selected = row
				picker.changes += 1
			}
			return true
		}
		return d.flying
	case .MOUSE_BUTTON_DOWN:
		row, over := row_at(d, event.button.x, event.button.y)
		picker.pressed = over
		if row >= 0 && event.button.button == sdl3.BUTTON_LEFT {
			picker.selected = row
			choose(d)
			// Until it is let go, the button is not the view's either.
			picker.pressed = true
		}
		return over || d.flying
	case .MOUSE_WHEEL:
		if _, over := row_at(d, event.wheel.mouse_x, event.wheel.mouse_y); over {
			last := max(len(picker.rows) - picker.visible, 0)
			picker.first = clamp(picker.first - 3 * int(event.wheel.integer_y), 0, last)
			picker.changes += 1
			return true
		}
		return d.flying
	}
	return false
}

@(private = "file")
repeats_in_list :: proc(key: sdl3.Keycode) -> bool {
	switch key {
	case sdl3.K_ESCAPE, sdl3.K_RETURN, sdl3.K_KP_ENTER, sdl3.K_TAB, sdl3.K_LEFT, sdl3.K_RIGHT:
		return false
	}
	return true
}

@(private = "file")
picker_key :: proc(d: ^State, key: sdl3.Keycode) {
	picker := &d.picker
	page := max(picker.visible - 1, 1)
	switch key {
	case sdl3.K_ESCAPE:
		picker_close(d)
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		choose(d)
	case sdl3.K_UP:
		picker_move(picker, -1)
	case sdl3.K_DOWN:
		picker_move(picker, 1)
	case sdl3.K_PAGEUP:
		picker_move(picker, -page)
	case sdl3.K_PAGEDOWN:
		picker_move(picker, page)
	case sdl3.K_HOME:
		picker_move(picker, -len(picker.rows))
	case sdl3.K_END:
		picker_move(picker, len(picker.rows))
	case sdl3.K_TAB, sdl3.K_RIGHT:
		list_entries(d, Picker_Kind((int(picker.kind) + 1) % len(Picker_Kind)))
	case sdl3.K_LEFT:
		list_entries(d, Picker_Kind((int(picker.kind) + len(Picker_Kind) - 1) % len(Picker_Kind)))
	case sdl3.K_BACKSPACE:
		if picker.filter_length > 0 {
			_, size := utf8.decode_last_rune(picker.filter[:picker.filter_length])
			picker.filter_length -= size
			picker_filter(picker)
		}
	}
}

// A place in the window, which events give in its own units, in pixels.
@(private)
pointer_pixels :: proc(d: ^State, x, y: f32) -> [2]f32 {
	density := sdl3.GetWindowPixelDensity(d.window)
	return {x, y} * (density if density > 0 else 1)
}

// Whether `at` is in an area of x, y, width and height.
@(private)
inside :: proc(area: [4]f32, at: [2]f32) -> bool {
	return at.x >= area.x && at.x < area.x + area.z && at.y >= area.y && at.y < area.y + area.w
}

// The row of an entry under a point of the window, -1 for none, and whether the point
// is over the list at all.
@(private = "file")
row_at :: proc(d: ^State, x, y: f32) -> (row: int, over: bool) {
	picker := &d.picker
	at := pointer_pixels(d, x, y)
	if !inside(picker.area, at) {
		return -1, false
	}
	if at.y < picker.list_top || picker.row_height <= 0 {
		return -1, true
	}

	line := int((at.y - picker.list_top) / picker.row_height)
	row = picker.first + line
	if line >= picker.visible || row >= len(picker.rows) || picker.rows[row].entry < 0 {
		return -1, true
	}
	return row, true
}

@(private)
draw_picker :: proc(hud: ^Hud, d: ^State) {
	WIDTH :: 440

	picker := &d.picker
	s := hud.scale
	pad := PAD * s
	letter := text_size(hud.fonts, .Small, "x")
	body := text_size(hud.fonts, .Body, "x")
	row := body.y + LINE_GAP * s
	x, y := MARGIN * s, MARGIN * s
	w := min(WIDTH * s, hud.width - 2 * x)
	h := hud.height - 2 * y
	card(hud, x, y, w, h)

	left, right := x + pad, x + w - pad
	at := y + pad
	column := left
	for title, kind in KIND_TITLES {
		draw_text(hud.fonts, .Body, column, at, title, ACCENT if kind == picker.kind else DIM)
		column += text_size(hud.fonts, .Body, title).x + 2 * body.x
	}

	shown := 0
	for line in picker.rows {
		shown += int(line.entry >= 0)
	}

	count := fmt.tprintf("%d of %d", shown, len(picker.entries))
	draw_right(hud, .Small, right, at + body.y - letter.y, count, DIM)
	at += row + LINE_GAP * s

	field := row + LINE_GAP * s
	rounded_rect(hud.renderer, left, at, right - left, field, 4 * s, KEYCAP)
	filter := string(picker.filter[:picker.filter_length])
	inset := 6 * s
	text_y := at + (field - body.y) / 2
	if filter == "" {
		draw_text(hud.fonts, .Body, left + inset + body.x, text_y, "type to filter", DIM)
	} else {
		draw_text(hud.fonts, .Body, left + inset, text_y, filter, TEXT)
	}

	cursor := left + inset + text_size(hud.fonts, .Body, filter).x
	fill(hud.renderer, cursor, text_y, max(1, s), body.y, ACCENT)
	at += field + GROUP_GAP * s

	// The note of the selected entry and the keys go under the list.
	foot := y + h - pad - 2 * letter.y - LINE_GAP * s
	picker.area = {x, y, w, h}
	picker.list_top, picker.row_height = at, row
	picker.visible = max(int((foot - GROUP_GAP * s - at) / row), 1)
	scroll(picker)

	letters := int((right - left) / max(body.x, 1))
	last := min(picker.first + picker.visible, len(picker.rows))
	for line, i in picker.rows[picker.first:last] {
		if line.entry < 0 {
			draw_text(hud.fonts, .Small, left, at + body.y - letter.y, line.heading, DIM)
			at += row
			continue
		}
		if picker.first + i == picker.selected {
			fill(hud.renderer, left - inset, at - s, right - left + 2 * inset, row, RULE)
		}

		entry := picker.entries[line.entry]
		color := ACCENT if line.entry == picker.current else TEXT
		room := letters - utf8.rune_count_in_string(entry.detail) - 2
		draw_text(hud.fonts, .Body, left, at, shortened(entry.name, max(room, 8)), color)
		draw_right(hud, .Small, right, at + body.y - letter.y, entry.detail, DIM)
		at += row
	}
	if len(picker.rows) == 0 {
		draw_text(hud.fonts, .Body, left, at, "nothing matches", DIM)
	}

	small_letters := int((right - left) / max(letter.x, 1))
	if picker.selected >= 0 {
		entry := picker.entries[picker.rows[picker.selected].entry]
		note, _ := strings.remove_all(entry.note, "`", context.temp_allocator)
		draw_text(hud.fonts, .Small, left, foot, shortened(note, small_letters), TEXT)
	}

	keys := shortened("enter show   tab next list   esc close", small_letters)
	draw_text(hud.fonts, .Small, left, foot + letter.y + LINE_GAP * s, keys, DIM)
}

// Keeps the list within its ends and, if asked to, the selected row and a heading over
// it in view.
@(private)
scroll :: proc(picker: ^Picker) {
	if picker.reveal && picker.selected >= 0 {
		top := picker.selected
		if top > 0 && picker.rows[top - 1].entry < 0 && picker.visible > 1 {
			top -= 1
		}
		picker.first = min(picker.first, top)
		picker.first = max(picker.first, picker.selected - picker.visible + 1)
	}

	picker.reveal = false
	picker.first = clamp(picker.first, 0, max(len(picker.rows) - picker.visible, 0))
}
