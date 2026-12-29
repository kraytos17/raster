package catalogue

// The list of sample models: their order and sections, how each is first seen, and
// what the documentation says about them. The format is described in the file.

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "src:logs"

PATH :: "assets/models/catalogue.txt"

// How a model is first seen, angles in radians.
View :: struct {
	yaw, pitch: f32,
	zoom:       f32, // times closer than what shows all of it
	at:         [3]f32, // from the middle of the model, in radii of it
	distance:   f32, // in radii, from inside the model; 0 for as `zoom` has it
}

// Slightly from above and aside.
DEFAULT_VIEW :: View {
	yaw   = -0.55,
	pitch = -0.22,
	zoom  = 1,
}

Entry :: struct {
	name, triangles, licence, note: string,
	section:                        int,
	view:                           View,
}

Section :: struct {
	title, text: string,
}

// The strings point into `source`.
Catalogue :: struct {
	source:   string,
	sections: [dynamic]Section,
	entries:  [dynamic]Entry,
}

// Empty if there is no file or it is malformed.
load :: proc(path := PATH, allocator := context.allocator) -> (list: Catalogue, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		logs.warn(.Load, "cannot read the model list %q: %v", path, err)
		return {}, false
	}

	bad_line: int
	list, bad_line = parse(string(data), allocator)
	if bad_line != 0 {
		destroy(&list, allocator)
		logs.warn(.Load, "model list %q is ignored, line %d is malformed", path, bad_line)
		return {}, false
	}
	logs.debug(
		.Load,
		"model list %q: %d models in %d sections",
		path,
		len(list.entries),
		len(list.sections),
	)
	return list, true
}

destroy :: proc(list: ^Catalogue, allocator := context.allocator) {
	delete(list.source, allocator)
	delete(list.sections)
	delete(list.entries)
	list^ = {}
}

// Takes over `source`, also when a line is malformed: the number of the first is
// returned, 0 for none.
parse :: proc(source: string, allocator := context.allocator) -> (list: Catalogue, bad_line: int) {
	list = {
		source   = source,
		sections = make([dynamic]Section, allocator),
		entries  = make([dynamic]Entry, allocator),
	}

	rest, number := source, 0
	for line in strings.split_lines_iterator(&rest) {
		number += 1
		text := strings.trim_space(line)
		switch {
		case text == "" || text[0] == '#':
		case text[0] == '[' && text[len(text) - 1] == ']':
			append(&list.sections, Section{title = text[1:len(text) - 1]})
		case len(list.sections) == 0:
			logs.debug(.Load, "line %d comes before the first [section]: %q", number, text)
			return list, number
		case text[0] == '>':
			list.sections[len(list.sections) - 1].text = strings.trim_space(text[1:])
		case:
			entry, ok := parse_entry(text)
			if !ok {
				logs.debug(.Load, "line %d is not a valid entry: %q", number, text)
				return list, number
			}

			entry.section = len(list.sections) - 1
			append(&list.entries, entry)
		}
	}
	return list, 0
}

// The `|`-separated fields of `line`, trimmed, filling `fields`. True when
// there are exactly `len(fields)` of them; a trailing `|` adds none.
split_fields :: proc(line: string, fields: []string) -> bool {
	rest, count := line, 0
	for field in strings.split_iterator(&rest, "|") {
		if count < len(fields) {
			fields[count] = strings.trim_space(field)
		}
		count += 1
	}
	return count == len(fields)
}

@(private = "file")
parse_entry :: proc(line: string) -> (entry: Entry, ok: bool) {
	fields: [5]string
	if !split_fields(line, fields[:]) || fields[0] == "" {
		logs.debug(.Load, "entry %q does not have %d fields and a name", line, len(fields))
		return {}, false
	}

	view := parse_view(fields[3]) or_return
	return {
			name = fields[0],
			triangles = fields[1],
			licence = fields[2],
			view = view,
			note = fields[4],
		},
		true
}

@(private = "file")
parse_view :: proc(text: string) -> (view: View, ok: bool) {
	view = DEFAULT_VIEW
	rest := text
	for word in strings.fields_iterator(&rest) {
		equals := strings.index_byte(word, '=')
		if equals < 0 {
			logs.debug(.Load, "view setting %q has no equals sign", word)
			return {}, false
		}

		key, value := word[:equals], word[equals + 1:]
		if key == "at" {
			for &x in view.at {
				part, has_part := strings.split_iterator(&value, ",")
				if !has_part {
					logs.debug(.Load, "view setting %q needs 3 numbers", word)
					return {}, false
				}

				number_ok: bool
				x, number_ok = strconv.parse_f32(part)
				if !number_ok {
					logs.debug(.Load, "view setting %q: %q is not a number", word, part)
					return {}, false
				}
			}
			if value != "" {
				logs.debug(.Load, "view setting %q has more than 3 numbers", word)
				return {}, false
			}
			continue
		}

		number, number_ok := strconv.parse_f32(value)
		if !number_ok {
			logs.debug(.Load, "view setting %q: %q is not a number", word, value)
			return {}, false
		}
		switch key {
		case "yaw":
			view.yaw = math.to_radians(number)
		case "pitch":
			view.pitch = math.to_radians(number)
		case "zoom":
			view.zoom = number
		case "distance":
			view.distance = number
		case:
			logs.debug(
				.Load,
				"unknown view setting %q, only yaw, pitch, zoom, distance and at exist",
				key,
			)
			return {}, false
		}
	}
	if !(view.zoom > 0 && view.distance >= 0) {
		logs.debug(
			.Load,
			"view zoom %.2f must be above 0 and distance %.2f at least 0",
			view.zoom,
			view.distance,
		)
		return view, false
	}
	return view, true
}

find :: proc(list: ^Catalogue, name: string) -> (entry: ^Entry, found: bool) {
	for &candidate in list.entries {
		if candidate.name == name {
			return &candidate, true
		}
	}
	return nil, false
}

// Where a model comes in the order: listed ones as listed, others before the last
// section.
rank :: proc(list: ^Catalogue, name: string) -> int {
	first_of_last := len(list.entries)
	for entry, i in list.entries {
		if entry.name == name {
			return 2 * i + 1
		}
		if entry.section == len(list.sections) - 1 {
			first_of_last = min(first_of_last, i)
		}
	}
	return 2 * first_of_last
}
