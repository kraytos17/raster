package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "src:presenter"

@(private)
Cli_Options :: struct {
	term_mode:     bool,
	gltf_path:     string,
	variant_arg:   string,
	glyphs:        presenter.Glyph_Mode,
	term_protocol: string,
	frame_limit:   int,
	fps:           int, // terminal frame cap, 0 = uncapped
	width, height: int, // window size
	fixed_size:    bool, // never render below the output size
	no_antialias:  bool, // leave edges jagged
	hard_shadows:  bool, // single-sample shadows on a fixed-size map
	supersample:   bool, // four samples per pixel while the view is still
	demo:          bool, // the interactive showcase
}

@(private = "file")
TERM_PROTOCOLS :: "'kitty', 'iterm2', 'sixel', or 'unicode'"

// Whether RASTER_TERM_PROTOCOL, where terminal mode would use it, names a
// protocol. Prints why not. Unset and empty both leave the protocol to be
// detected.
@(private)
check_term_protocol_env :: proc(
	options: Cli_Options,
	lookup: proc(name: string) -> (string, bool),
) -> bool {
	if !options.term_mode || options.term_protocol != "" {
		return true
	}

	value, found := lookup("RASTER_TERM_PROTOCOL")
	if !found || value == "" {
		return true
	}
	if _, known := presenter.term_protocol_from_override(value); !known {
		fmt.eprintfln("raster-odin: RASTER_TERM_PROTOCOL requires %s", TERM_PROTOCOLS)
		return false
	}
	return true
}

// Parses "WIDTHxHEIGHT" with both within MIN_EXTENT..=MAX_EXTENT.
@(private)
parse_size_arg :: proc(arg: string) -> (width, height: int, ok: bool) {
	separator := strings.index_byte(arg, 'x')
	if separator < 0 {
		return 0, 0, false
	}

	width = strconv.parse_int(arg[:separator], 10) or_return
	height = strconv.parse_int(arg[separator + 1:], 10) or_return
	ok = min(width, height) >= MIN_EXTENT && max(width, height) <= MAX_EXTENT
	return width, height, ok
}

@(private)
parse_cli_args :: proc(args: []string) -> (Cli_Options, bool) {
	options := Cli_Options {
		glyphs = .Quadrant,
		fps    = DEFAULT_FPS,
		width  = WIDTH,
		height = HEIGHT,
	}

	gltf_missing, variant_missing, glyphs_invalid: bool
	term_protocol_invalid, fps_invalid, size_invalid, frames_invalid: bool
	size_given: bool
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
		case "--demo":
			options.demo = true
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
			if w, h, ok := parse_size_arg(value); ok {
				options.width, options.height = w, h
				size_given = true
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
			_, known := presenter.term_protocol_from_override(value)
			term_protocol_invalid |= !known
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
	if frames_invalid {
		fmt.eprintln("raster-odin: --frames requires a frame count (0 = unlimited)")
		return {}, false
	}
	if options.demo {
		if options.term_mode {
			fmt.eprintln("raster-odin: --demo needs the window, not --terminal")
			return {}, false
		}
		if !size_given {
			options.width, options.height = DEMO_WIDTH, DEMO_HEIGHT
		}
	}
	return options, true
}
