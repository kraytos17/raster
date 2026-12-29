package ui

// A list to choose from: typing filters it, the arrows, the wheel or the pointer
// select.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "vendor:sdl3"

// An entry of a list.
Entry :: struct {
	path:                        string, // owned; "" for none
	name, note, detail, section: string, // of the path, the caller's or constant
}

// A line of the list: an entry, or the heading over the ones that follow.
Row :: struct {
	entry:   int, // -1 for a heading
	heading: string,
}

List :: struct {
	open:       bool,
	pressed:    bool, // a mouse button went down on the list and is still held
	entries:    [dynamic]Entry,
	rows:       [dynamic]Row, // what the filter leaves
	filter:     [dynamic; 48]u8,
	selected:   int, // of rows; -1 if there is nothing to select
	first:      int, // row at the top
	reveal:     bool, // the selected row has to be scrolled into view
	current:    int, // the entry that is shown now
	changes:    int, // for the overlay to notice them
	// Where it was last drawn, in pixels.
	area:       [4]f32, // x, y, width and height
	list_top:   f32,
	row_height: f32,
	visible:    int, // rows
}

// What an event asked of the list.
Result :: enum {
	Pass, // not for the list
	Taken,
	Chosen, // the selected entry
	Closed,
	Next_Tab,
	Previous_Tab,
}

list_destroy :: proc(list: ^List) {
	list_clear(list)
	delete(list.entries)
	delete(list.rows)
}

// Empties the list and its filter.
list_clear :: proc(list: ^List) {
	for entry in list.entries {
		delete(entry.path)
	}
	clear(&list.entries)
	clear(&list.filter)
}

// Keeps the entries that have every word of the filter in their name, note or section,
// and selects the first.
list_filter :: proc(list: ^List) {
	clear(&list.rows)
	filter := string(list.filter[:])
	words := strings.fields(
		strings.to_lower(filter, context.temp_allocator),
		context.temp_allocator,
	)

	section := ""
	list.selected = -1
	entries: for entry, i in list.entries {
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
			append(&list.rows, Row{-1, section})
		}
		if list.selected < 0 {
			list.selected = len(list.rows)
		}
		append(&list.rows, Row{entry = i})
	}

	list.first, list.reveal = 0, true
	list.changes += 1
}

// Moves the selection by `step` entries, over headings, and stops at both ends.
list_move :: proc(list: ^List, step: int) {
	left := abs(step)
	direction := 1 if step > 0 else -1
	for at := list.selected + direction; left > 0; at += direction {
		if at < 0 || at >= len(list.rows) {
			break
		}
		if list.rows[at].entry >= 0 {
			list.selected = at
			left -= 1
		}
	}

	list.reveal = true
	list.changes += 1
}

// Takes what is meant for the open list. `density` is pixels per unit of the event's
// places. With `capture_all`, the mouse is the list's wherever it is.
list_event :: proc(list: ^List, event: sdl3.Event, density: f32, capture_all: bool) -> Result {
	// A click that began on the list ends there, also if it closed it.
	if list.pressed {
		#partial switch event.type {
		case .MOUSE_BUTTON_UP:
			list.pressed = false
			return .Taken
		case .MOUSE_MOTION, .MOUSE_BUTTON_DOWN:
			return .Taken
		}
	}
	if !list.open {
		return .Pass
	}

	elsewhere: Result = .Taken if capture_all else .Pass
	#partial switch event.type {
	case .KEY_DOWN:
		// Enter still held from opening the list chooses nothing.
		if !event.key.repeat || repeats_in_list(event.key.key) {
			return list_key(list, event.key.key)
		}
		return .Taken
	case .TEXT_INPUT:
		for letter in string(event.text.text) {
			bytes, size := utf8.encode_rune(letter)
			// Whole letters only: append would cut one that does not fit.
			if letter >= ' ' && len(list.filter) + size <= cap(list.filter) {
				append(&list.filter, ..bytes[:size])
			}
		}
		list_filter(list)
		return .Taken
	case .MOUSE_MOTION:
		// Not over the list, a drag that began elsewhere goes on.
		if event.motion.state != {} {
			return elsewhere
		}
		if row, over := row_at(list, [2]f32{event.motion.x, event.motion.y} * density); over {
			if row >= 0 && row != list.selected {
				list.selected = row
				list.changes += 1
			}
			return .Taken
		}
	case .MOUSE_BUTTON_DOWN:
		row, over := row_at(list, [2]f32{event.button.x, event.button.y} * density)
		list.pressed = over
		if row >= 0 && event.button.button == sdl3.BUTTON_LEFT {
			list.selected = row
			return .Chosen
		}
		return .Taken if over else elsewhere
	case .MOUSE_WHEEL:
		at := [2]f32{event.wheel.mouse_x, event.wheel.mouse_y} * density
		if _, over := row_at(list, at); over {
			last := max(len(list.rows) - list.visible, 0)
			list.first = clamp(list.first - 3 * int(event.wheel.integer_y), 0, last)
			list.changes += 1
			return .Taken
		}
	case:
		return .Pass
	}
	return elsewhere
}

@(private = "file")
list_key :: proc(list: ^List, key: sdl3.Keycode) -> Result {
	page := max(list.visible - 1, 1)
	switch key {
	case sdl3.K_ESCAPE:
		return .Closed
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		return .Chosen
	case sdl3.K_UP:
		list_move(list, -1)
	case sdl3.K_DOWN:
		list_move(list, 1)
	case sdl3.K_PAGEUP:
		list_move(list, -page)
	case sdl3.K_PAGEDOWN:
		list_move(list, page)
	case sdl3.K_HOME:
		list_move(list, -len(list.rows))
	case sdl3.K_END:
		list_move(list, len(list.rows))
	case sdl3.K_TAB, sdl3.K_RIGHT:
		return .Next_Tab
	case sdl3.K_LEFT:
		return .Previous_Tab
	case sdl3.K_BACKSPACE:
		if len(list.filter) > 0 {
			_, size := utf8.decode_last_rune(list.filter[:])
			resize(&list.filter, len(list.filter) - size)
			list_filter(list)
		}
	}
	return .Taken
}

@(private = "file")
repeats_in_list :: proc(key: sdl3.Keycode) -> bool {
	switch key {
	case sdl3.K_ESCAPE, sdl3.K_RETURN, sdl3.K_KP_ENTER, sdl3.K_TAB, sdl3.K_LEFT, sdl3.K_RIGHT:
		return false
	}
	return true
}

// Whether `at` is in an area of x, y, width and height.
inside :: proc(area: [4]f32, at: [2]f32) -> bool {
	return at.x >= area.x && at.x < area.x + area.z && at.y >= area.y && at.y < area.y + area.w
}

// The row of an entry under a point in pixels, -1 for none, and whether the point is
// over the list at all.
@(private = "file")
row_at :: proc(list: ^List, at: [2]f32) -> (row: int, over: bool) {
	if !inside(list.area, at) {
		return -1, false
	}
	if at.y < list.list_top || list.row_height <= 0 {
		return -1, true
	}

	line := int((at.y - list.list_top) / list.row_height)
	row = list.first + line
	if line >= list.visible || row >= len(list.rows) || list.rows[row].entry < 0 {
		return -1, true
	}
	return row, true
}

// The list in a card down the left side, under the titles of its tabs.
draw_list :: proc(canvas: ^Canvas, list: ^List, titles: []string, tab: int) {
	WIDTH :: 440

	s := canvas.scale
	pad := PAD * s
	letter := text_size(canvas.fonts, .Small, "x")
	body := text_size(canvas.fonts, .Body, "x")
	row := body.y + LINE_GAP * s
	x, y := MARGIN * s, MARGIN * s
	w := min(WIDTH * s, canvas.width - 2 * x)
	h := canvas.height - 2 * y
	card(canvas, x, y, w, h)

	left, right := x + pad, x + w - pad
	at := y + pad
	column := left
	for title, i in titles {
		draw_text(canvas.fonts, .Body, column, at, title, ACCENT if i == tab else DIM)
		column += text_size(canvas.fonts, .Body, title).x + 2 * body.x
	}

	shown := 0
	for line in list.rows {
		shown += int(line.entry >= 0)
	}

	count := fmt.tprintf("%d of %d", shown, len(list.entries))
	draw_right(canvas, .Small, right, at + body.y - letter.y, count, DIM)
	at += row + LINE_GAP * s

	field := row + LINE_GAP * s
	rounded_rect(canvas.renderer, left, at, right - left, field, 4 * s, KEYCAP)
	filter := string(list.filter[:])
	inset := 6 * s
	text_y := at + (field - body.y) / 2
	if filter == "" {
		draw_text(canvas.fonts, .Body, left + inset + body.x, text_y, "type to filter", DIM)
	} else {
		draw_text(canvas.fonts, .Body, left + inset, text_y, filter, TEXT)
	}

	cursor := left + inset + text_size(canvas.fonts, .Body, filter).x
	fill(canvas.renderer, cursor, text_y, max(1, s), body.y, ACCENT)
	at += field + GROUP_GAP * s

	// The note of the selected entry and the keys go under the list.
	foot := y + h - pad - 2 * letter.y - LINE_GAP * s
	list.area = {x, y, w, h}
	list.list_top, list.row_height = at, row
	list.visible = max(int((foot - GROUP_GAP * s - at) / row), 1)
	list_scroll(list)

	letters := int((right - left) / max(body.x, 1))
	last := min(list.first + list.visible, len(list.rows))
	for line, i in list.rows[list.first:last] {
		if line.entry < 0 {
			draw_text(canvas.fonts, .Small, left, at + body.y - letter.y, line.heading, DIM)
			at += row
			continue
		}
		if list.first + i == list.selected {
			fill(canvas.renderer, left - inset, at - s, right - left + 2 * inset, row, RULE)
		}

		entry := list.entries[line.entry]
		color := ACCENT if line.entry == list.current else TEXT
		room := letters - utf8.rune_count_in_string(entry.detail) - 2
		draw_text(canvas.fonts, .Body, left, at, shortened(entry.name, max(room, 8)), color)
		draw_right(canvas, .Small, right, at + body.y - letter.y, entry.detail, DIM)
		at += row
	}
	if len(list.rows) == 0 {
		draw_text(canvas.fonts, .Body, left, at, "nothing matches", DIM)
	}

	small_letters := int((right - left) / max(letter.x, 1))
	if list.selected >= 0 {
		entry := list.entries[list.rows[list.selected].entry]
		note, _ := strings.remove_all(entry.note, "`", context.temp_allocator)
		draw_text(canvas.fonts, .Small, left, foot, shortened(note, small_letters), TEXT)
	}

	keys := shortened("enter show   tab next list   esc close", small_letters)
	draw_text(canvas.fonts, .Small, left, foot + letter.y + LINE_GAP * s, keys, DIM)
}

// Keeps the list within its ends and, if asked to, the selected row and a heading over
// it in view.
list_scroll :: proc(list: ^List) {
	if list.reveal && list.selected >= 0 {
		top := list.selected
		if top > 0 && list.rows[top - 1].entry < 0 && list.visible > 1 {
			top -= 1
		}
		list.first = min(list.first, top)
		list.first = max(list.first, list.selected - list.visible + 1)
	}

	list.reveal = false
	list.first = clamp(list.first, 0, max(len(list.rows) - list.visible, 0))
}
