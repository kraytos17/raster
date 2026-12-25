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
	term_protocol_missing, fps_invalid, size_invalid, frames_invalid: bool
	for index := 0; index < len(args); index += 1 {
		if args[index] == "--fps" {
			parsed, ok := -1, false
			if index + 1 < len(args) {
				parsed, ok = strconv.parse_int(args[index + 1])
				index += 1
			}
			if ok && parsed >= 0 {
				options.fps = parsed
			} else {
				fps_invalid = true
			}
		}
		if args[index] == "--size" {
			size_invalid = true
			if index + 1 < len(args) {
				if w, h, ok := parse_size_arg(args[index + 1]); ok {
					options.width, options.height, size_invalid = w, h, false
				}
				index += 1
			}
		}
		if args[index] == "--fixed-resolution" {
			options.fixed_size = true
		}
		if args[index] == "--no-antialias" {
			options.no_antialias = true
		}
		if args[index] == "--hard-shadows" {
			options.hard_shadows = true
		}
		if args[index] == "--supersample" {
			options.supersample = true
		}
		if args[index] == "--terminal" {
			options.term_mode = true
		}
		if args[index] == "--gltf" {
			if index + 1 < len(args) {
				options.gltf_path = args[index + 1]
				index += 1
			} else {
				gltf_missing = true
			}
		}
		if args[index] == "--variant" {
			if index + 1 < len(args) {
				options.variant_arg = args[index + 1]
				index += 1
			} else {
				variant_missing = true
			}
		}
		if args[index] == "--glyphs" {
			if index + 1 < len(args) && args[index + 1] == "half" {
				options.glyphs = .Half
			} else if index + 1 < len(args) && args[index + 1] == "quad" {
				options.glyphs = .Quadrant
			} else if index + 1 < len(args) && args[index + 1] == "braille" {
				options.glyphs = .Braille
			} else {
				glyphs_invalid = true
			}
			if index + 1 < len(args) {
				index += 1
			}
		}
		if args[index] == "--term-protocol" {
			if index + 1 < len(args) {
				options.term_protocol = args[index + 1]
				index += 1
			} else {
				term_protocol_missing = true
			}
		}
		if args[index] == "--frames" {
			parsed, ok := -1, false
			if index + 1 < len(args) {
				parsed, ok = strconv.parse_int(args[index + 1])
				index += 1
			}
			if ok && parsed >= 0 {
				options.frame_limit = parsed
			} else {
				frames_invalid = true
			}
		}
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
	if term_protocol_missing {
		fmt.eprintln("raster-odin: --term-protocol requires a value")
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
	return options, true
}
