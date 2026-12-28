package catalogue

import "core:os"
import "core:strconv"
import "core:strings"
import "src:logs"

PANORAMAS_PATH :: "assets/panoramas.txt"

// How a panorama is shown. The format is described in the file.
Panorama :: struct {
	name, note: string,
	exposure:   f32, // times what the window finds by itself
	height:     f32, // it counts as taken from, in radii of the model; 0 for only a sky
}

// For those that are not listed.
DEFAULT_PANORAMA :: Panorama {
	exposure = 1,
	height   = 2,
}

// The strings point into `source`.
Panoramas :: struct {
	source:  string,
	entries: [dynamic]Panorama,
}

load_panoramas :: proc(path := PANORAMAS_PATH) -> (list: Panoramas, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		logs.warn(.Load, "cannot read the panorama list %q: %v", path, err)
		return {}, false
	}

	list, ok = parse_panoramas(string(data))
	if ok {
		logs.debug(.Load, "panorama list %q: %d panoramas", path, len(list.entries))
	} else {
		logs.warn(.Load, "panorama list %q is ignored, a line is malformed", path)
		destroy_panoramas(&list)
	}
	return list, ok
}

destroy_panoramas :: proc(list: ^Panoramas) {
	delete(list.source)
	delete(list.entries)
	list^ = {}
}

// Takes over `source`.
parse_panoramas :: proc(source: string) -> (list: Panoramas, ok: bool) {
	list.source = source
	rest := source
	for line in strings.split_lines_iterator(&rest) {
		text := strings.trim_space(line)
		if text == "" || text[0] == '#' {
			continue
		}

		fields: [4]string
		for &field in fields {
			part, found := strings.split_iterator(&text, "|")
			if !found {
				logs.debug(
					.Load,
					"panorama line %q has too few fields, %d are needed",
					line,
					len(fields),
				)
				return list, false
			}
			field = strings.trim_space(part)
		}

		entry := Panorama {
			name = fields[0],
			note = fields[3],
		}

		exposure_ok, height_ok: bool
		entry.exposure, exposure_ok = strconv.parse_f32(fields[1])
		entry.height, height_ok = strconv.parse_f32(fields[2])
		if text != "" || !exposure_ok || !height_ok || entry.exposure <= 0 || entry.height < 0 {
			logs.debug(
				.Load,
				"panorama line %q: exposure %q must be above 0, height %q at least 0, with nothing after the note",
				line,
				fields[1],
				fields[2],
			)
			return list, false
		}
		append(&list.entries, entry)
	}
	return list, true
}

// The entry of a panorama and its place in the order; unlisted ones come last.
find_panorama :: proc(list: ^Panoramas, name: string) -> (entry: Panorama, rank: int) {
	for candidate, i in list.entries {
		if candidate.name == name {
			return candidate, i
		}
	}
	return DEFAULT_PANORAMA, len(list.entries)
}
