package cli

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "src:logs"
import "src:term/caps"
import "src:term/cells"

WIDTH :: 640

HEIGHT :: 480

WINDOW_WIDTH :: 1280

WINDOW_HEIGHT :: 720

MIN_EXTENT :: 32

MAX_EXTENT :: 8192

DEFAULT_FPS :: 60

Window_Mode :: struct {
	size: Maybe([2]int), // nil = the default window size
}

Terminal_Mode :: struct {
	glyphs:      cells.Mode,
	protocol:    Maybe(caps.Protocol), // nil = detect
	fps:         int, // frame cap, 0 = uncapped
	supersample: bool, // four samples per pixel while the view is still
}

Mode :: union #no_nil {
	Window_Mode,
	Terminal_Mode,
}

Options :: struct {
	mode:         Mode,
	gltf_path:    string,
	variant_arg:  string,
	frame_limit:  int,
	fixed_size:   bool, // never render below the output size
	no_antialias: bool, // leave edges jagged
	hard_shadows: bool, // single-sample shadows on a fixed-size map
	log_console:  string, // levels as logs.parse_filter reads them, "" = not given
	log_file:     string,
	log_path:     string,
}

defaults :: proc() -> Options {
	return {mode = Window_Mode{}}
}

// The environment lookup the app runs on.
os_env :: proc(name: string) -> (string, bool) {
	return os.lookup_env_alloc(name, context.temp_allocator)
}

@(private = "file")
TERM_PROTOCOLS :: "'kitty', 'iterm2', 'sixel', or 'unicode'"

// Whether RASTER_TERM_PROTOCOL, where terminal mode would use it, names a
// protocol. Prints why not. Unset and empty both leave the protocol to be
// detected.
check_term_protocol_env :: proc(options: Options, lookup: caps.Env_Lookup) -> bool {
	mode, is_terminal := options.mode.(Terminal_Mode)
	if !is_terminal || mode.protocol != nil {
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
log_config :: proc(options: Options, lookup: caps.Env_Lookup) -> (config: logs.Config, ok: bool) {
	chosen :: proc(option, name: string, lookup: caps.Env_Lookup) -> string {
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


// The flags, in the order their errors are reported.
Option :: enum u8 {
	Gltf,
	Variant,
	Glyphs,
	Term_Protocol,
	Fps,
	Size,
	Log,
	Log_File,
	Log_Path,
	Frames,
	Terminal,
	Fixed_Resolution,
	No_Antialias,
	Hard_Shadows,
	Supersample,
}

@(private = "file", rodata)
NAMES: [Option]string = {
	.Gltf             = "--gltf",
	.Variant          = "--variant",
	.Glyphs           = "--glyphs",
	.Term_Protocol    = "--term-protocol",
	.Fps              = "--fps",
	.Size             = "--size",
	.Log              = "--log",
	.Log_File         = "--log-file",
	.Log_Path         = "--log-path",
	.Frames           = "--frames",
	.Terminal         = "--terminal",
	.Fixed_Resolution = "--fixed-resolution",
	.No_Antialias     = "--no-antialias",
	.Hard_Shadows     = "--hard-shadows",
	.Supersample      = "--supersample",
}

@(private = "file", rodata)
REQUIRES: [Option]string = #partial {
	.Gltf          = "a path",
	.Variant       = "a name or index",
	.Glyphs        = "'quad', 'half', or 'braille'",
	.Term_Protocol = TERM_PROTOCOLS,
	.Fps           = "a frame rate (0 = uncapped)",
	.Log           = LOG_LEVELS,
	.Log_File      = LOG_LEVELS,
	.Log_Path      = "a path",
	.Frames        = "a frame count (0 = unlimited)",
}

parse :: proc(args: []string) -> (Options, bool) {
	options := defaults()
	term_mode := false
	glyphs := cells.Mode.Quadrant
	protocol: Maybe(caps.Protocol)
	fps := DEFAULT_FPS
	supersample := false
	size: Maybe([2]int)
	fixed_size, no_antialias, hard_shadows := false, false, false

	bad: bit_set[Option]
	unknown: string
	for index := 0; index < len(args); index += 1 {
		// The argument after this one, which the flags that take a value consume.
		if args[index] == "--" {
			// `just run -- --frames 2` passes the separator through.
			continue
		}

		found_at, known := slice.linear_search(slice.enumerated_array(&NAMES), args[index])
		if !known {
			if unknown == "" {
				unknown = args[index]
			}
			continue
		}

		option := Option(found_at)
		value, has_value := "", index + 1 < len(args)
		if has_value {
			value = args[index + 1]
		}
		switch option {
		case .Gltf:
			options.gltf_path = value
			if !has_value {
				bad += {.Gltf}
			}
			index += 1
		case .Variant:
			options.variant_arg = value
			if !has_value {
				bad += {.Variant}
			}
			index += 1
		case .Glyphs:
			if at, ok := slice.linear_search(slice.enumerated_array(&cells.MODE_NAMES), value);
			   ok {
				glyphs = cells.Mode(at)
			} else {
				bad += {.Glyphs}
			}
			index += 1
		case .Term_Protocol:
			if p, forced := caps.from_override(value); forced {
				protocol = p
			} else {
				bad += {.Term_Protocol}
			}
			index += 1
		case .Fps:
			if parsed, ok := strconv.parse_int(value); ok && parsed >= 0 {
				fps = parsed
			} else {
				bad += {.Fps}
			}
			index += 1
		case .Size:
			if w, h, ok := parse_size(value); ok {
				size = [2]int{w, h}
			} else {
				bad += {.Size}
			}
			index += 1
		case .Log:
			options.log_console = value
			if _, readable := logs.parse_filter(value, .Off); !readable {
				bad += {.Log}
			}
			index += 1
		case .Log_File:
			options.log_file = value
			if _, readable := logs.parse_filter(value, .Off); !readable {
				bad += {.Log_File}
			}
			index += 1
		case .Log_Path:
			options.log_path = value
			if value == "" {
				bad += {.Log_Path}
			}
			index += 1
		case .Frames:
			if parsed, ok := strconv.parse_int(value); ok && parsed >= 0 {
				options.frame_limit = parsed
			} else {
				bad += {.Frames}
			}
			index += 1
		case .Terminal:
			term_mode = true
		case .Fixed_Resolution:
			fixed_size = true
		case .No_Antialias:
			no_antialias = true
		case .Hard_Shadows:
			hard_shadows = true
		case .Supersample:
			supersample = true
		}
	}
	if unknown != "" {
		fmt.eprintfln("raster-odin: unknown argument: %s", unknown)
		return {}, false
	}
	for option in Option {
		if option in bad {
			if option == .Size {
				fmt.eprintfln(
					"raster-odin: --size requires WIDTHxHEIGHT, each %d to %d",
					MIN_EXTENT,
					MAX_EXTENT,
				)
			} else {
				fmt.eprintfln("raster-odin: %s requires %s", NAMES[option], REQUIRES[option])
			}
			return {}, false
		}
	}

	options.fixed_size = fixed_size
	options.no_antialias = no_antialias
	options.hard_shadows = hard_shadows
	if term_mode {
		options.mode = Terminal_Mode {
			glyphs      = glyphs,
			protocol    = protocol,
			fps         = fps,
			supersample = supersample,
		}
	} else {
		options.mode = Window_Mode {
			size = size,
		}
	}
	return options, true
}
