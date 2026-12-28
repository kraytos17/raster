package cli

import "core:fmt"
import "core:strconv"
import "core:strings"
import "src:logs"
import "src:term/caps"
import "src:term/cells"

Options :: struct {
	term_mode:     bool,
	gltf_path:     string,
	variant_arg:   string,
	glyphs:        cells.Mode,
	term_protocol: string,
	frame_limit:   int,
	fps:           int, // terminal frame cap, 0 = uncapped
	width, height: int, // window size
	size_given:    bool, // it was asked for
	fixed_size:    bool, // never render below the output size
	no_antialias:  bool, // leave edges jagged
	hard_shadows:  bool, // single-sample shadows on a fixed-size map
	supersample:   bool, // terminal: four samples per pixel while the view is still
	log_console:   string, // levels as logs.parse_filter reads them, "" = not given
	log_file:      string,
	log_path:      string,
}

@(private = "file")
TERM_PROTOCOLS :: "'kitty', 'iterm2', 'sixel', or 'unicode'"

// Whether RASTER_TERM_PROTOCOL, where terminal mode would use it, names a
// protocol. Prints why not. Unset and empty both leave the protocol to be
// detected.
check_term_protocol_env :: proc(
	options: Options,
	lookup: proc(name: string) -> (string, bool),
) -> bool {
	if !options.term_mode || options.term_protocol != "" {
		return true
	}

	value, found := lookup("RASTER_TERM_PROTOCOL")
	if !found || value == "" {
		return true
	}
	if _, known := caps.from_override(value); !known {
		fmt.eprintfln("raster-odin: RASTER_TERM_PROTOCOL requires %s", TERM_PROTOCOLS)
		return false
	}
	return true
}

@(private = "file")
LOG_LEVELS ::
	"a level (trace, debug, info, warning, error, fatal, off) or AREA=LEVEL, " + "comma separated"

// What to log where: as the options say, else RASTER_LOG, RASTER_LOG_FILE and
// RASTER_LOG_PATH, where empty counts as unset. The terminal gets warnings unless told
// otherwise, the file debug messages and whatever the terminal gets. False, with the
// reason printed, if a variable cannot be read.
log_config :: proc(
	options: Options,
	lookup: proc(name: string) -> (string, bool),
) -> (
	config: logs.Config,
	ok: bool,
) {
	chosen :: proc(option, name: string, lookup: proc(name: string) -> (string, bool)) -> string {
		if option != "" {
			return option
		}

		value, found := lookup(name)
		return value if found else ""
	}

	filter :: proc(text, name: string, fallback: logs.Level) -> (logs.Filter, bool) {
		if text == "" {
			return logs.everything(fallback), true
		}

		read, read_ok := logs.parse_filter(text, fallback)
		if !read_ok {
			fmt.eprintfln("raster-odin: %s requires %s", name, LOG_LEVELS)
		}
		return read, read_ok
	}

	file := chosen(options.log_file, "RASTER_LOG_FILE", lookup)
	console := chosen(options.log_console, "RASTER_LOG", lookup)
	config.console = filter(console, "RASTER_LOG", .Warning) or_return
	config.file = filter(file, "RASTER_LOG_FILE", .Debug) or_return
	config.path = chosen(options.log_path, "RASTER_LOG_PATH", lookup)
	if file == "" {
		for &level, area in config.file {
			level = min(level, config.console[area])
		}
	}
	return config, true
}

// Parses "WIDTHxHEIGHT" with both within MIN_EXTENT..=MAX_EXTENT.
@(private)
parse_size :: proc(arg: string) -> (width, height: int, ok: bool) {
	separator := strings.index_byte(arg, 'x')
	if separator < 0 {
		return 0, 0, false
	}

	width = strconv.parse_int(arg[:separator], 10) or_return
	height = strconv.parse_int(arg[separator + 1:], 10) or_return
	ok = min(width, height) >= MIN_EXTENT && max(width, height) <= MAX_EXTENT
	return width, height, ok
}


parse :: proc(args: []string) -> (Options, bool) {
	options := Options {
		glyphs = .Quadrant,
		fps    = DEFAULT_FPS,
		width  = WIDTH,
		height = HEIGHT,
	}

	gltf_missing, variant_missing, glyphs_invalid: bool
	term_protocol_invalid, fps_invalid, size_invalid, frames_invalid: bool
	log_invalid, log_file_invalid, log_path_invalid: bool
	unknown: string
	for index := 0; index < len(args); index += 1 {
		// The argument after this one, which the flags that take a value consume.
		value, has_value := "", index + 1 < len(args)
		if has_value {
			value = args[index + 1]
		}
		switch args[index] {
		case "--":
		// `just run -- --frames 2` passes the separator through.
		case "--fixed-resolution":
			options.fixed_size = true
		case "--no-antialias":
			options.no_antialias = true
		case "--hard-shadows":
			options.hard_shadows = true
		case "--supersample":
			options.supersample = true
		case "--terminal":
			options.term_mode = true
		case "--fps":
			parsed, ok := strconv.parse_int(value)
			if ok && parsed >= 0 {
				options.fps = parsed
			} else {
				fps_invalid = true
			}
			index += 1
		case "--frames":
			parsed, ok := strconv.parse_int(value)
			if ok && parsed >= 0 {
				options.frame_limit = parsed
			} else {
				frames_invalid = true
			}
			index += 1
		case "--size":
			if w, h, ok := parse_size(value); ok {
				options.width, options.height = w, h
				options.size_given = true
			} else {
				size_invalid = true
			}
			index += 1
		case "--gltf":
			options.gltf_path = value
			gltf_missing |= !has_value
			index += 1
		case "--variant":
			options.variant_arg = value
			variant_missing |= !has_value
			index += 1
		case "--glyphs":
			switch value {
			case "quad":
				options.glyphs = .Quadrant
			case "half":
				options.glyphs = .Half
			case "braille":
				options.glyphs = .Braille
			case:
				glyphs_invalid = true
			}
			index += 1
		case "--term-protocol":
			options.term_protocol = value
			_, known := caps.from_override(value)
			term_protocol_invalid |= !known
			index += 1
		case "--log":
			options.log_console = value
			_, readable := logs.parse_filter(value, .Off)
			log_invalid |= !readable
			index += 1
		case "--log-file":
			options.log_file = value
			_, readable := logs.parse_filter(value, .Off)
			log_file_invalid |= !readable
			index += 1
		case "--log-path":
			options.log_path = value
			log_path_invalid |= value == ""
			index += 1
		case:
			if unknown == "" {
				unknown = args[index]
			}
		}
	}
	if unknown != "" {
		fmt.eprintfln("raster-odin: unknown argument: %s", unknown)
		return {}, false
	}
	if gltf_missing {
		fmt.eprintln("raster-odin: --gltf requires a path")
		return {}, false
	}
	if variant_missing {
		fmt.eprintln("raster-odin: --variant requires a name or index")
		return {}, false
	}
	if glyphs_invalid {
		fmt.eprintln("raster-odin: --glyphs requires 'quad', 'half', or 'braille'")
		return {}, false
	}
	if term_protocol_invalid {
		fmt.eprintln(
			"raster-odin: --term-protocol requires 'kitty', 'iterm2', 'sixel', or 'unicode'",
		)
		return {}, false
	}
	if fps_invalid {
		fmt.eprintln("raster-odin: --fps requires a frame rate (0 = uncapped)")
		return {}, false
	}
	if size_invalid {
		fmt.eprintfln(
			"raster-odin: --size requires WIDTHxHEIGHT, each %d to %d",
			MIN_EXTENT,
			MAX_EXTENT,
		)
		return {}, false
	}
	if log_invalid || log_file_invalid {
		name := "--log" if log_invalid else "--log-file"
		fmt.eprintfln("raster-odin: %s requires %s", name, LOG_LEVELS)
		return {}, false
	}
	if log_path_invalid {
		fmt.eprintln("raster-odin: --log-path requires a path")
		return {}, false
	}
	if frames_invalid {
		fmt.eprintln("raster-odin: --frames requires a frame count (0 = unlimited)")
		return {}, false
	}
	if !options.term_mode && !options.size_given {
		options.width, options.height = WINDOW_WIDTH, WINDOW_HEIGHT
	}
	return options, true
}
