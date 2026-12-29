package main

// Offline development tools: asset generators, an ANSI output decoder and the
// terminal presenter regression check. Run from the repository root.

import "core:fmt"
import "core:os"
import "core:strconv"
import "src:catalogue"
import "src:logs"
import "src:tools/decode"
import "src:tools/envmap"
import "src:tools/inspect"
import "src:tools/normalmap"
import "src:tools/output"
import "src:tools/tables"
import "src:tools/termcheck"

USAGE :: `usage: tools COMMAND [ARGS]

  env-map [DIR]                    sky and studio lighting (default assets/textures)
  normal-map [DIR]                 PBR demo normal map (default assets/textures)
  catalogue                        model tables of docs/sample-models.md
  check-assets                     whether the sample assets are complete and load
  ansi-to-png INPUT OUTPUT [SCALE] draw captured terminal output (default scale 4)
  terminal-check [MODEL]           pty regression check of ./bin/raster --terminal`

main :: proc() {
	logs.init({console = logs.everything(.Warning), file = logs.everything(.Off)})
	if !run(os.args[1:]) {
		os.exit(1)
	}
}

@(private = "file")
write_catalogue :: proc(path: string) -> bool {
	list, ok := catalogue.load()
	if !ok {
		fmt.eprintln("tools: could not read", catalogue.PATH)
		return false
	}

	defer catalogue.destroy(&list)
	document, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		fmt.eprintfln("tools: could not read %s: %v", path, os.error_string(err))
		return false
	}

	updated, marked := tables.update_document(&list, string(document), context.temp_allocator)
	if !marked {
		fmt.eprintfln("tools: %s has no marks for the tables", path)
		return false
	}
	return output.write_file(path, transmute([]byte)updated)
}

@(private = "file")
run :: proc(args: []string) -> bool {
	if len(args) == 0 {
		fmt.eprintln(USAGE)
		return false
	}

	command, rest := args[0], args[1:]
	switch command {
	case "env-map":
		if len(rest) <= 1 {
			return envmap.generate(rest[0] if len(rest) == 1 else "assets/textures")
		}
	case "normal-map":
		if len(rest) <= 1 {
			return normalmap.generate(rest[0] if len(rest) == 1 else "assets/textures")
		}
	case "catalogue":
		if len(rest) == 0 {
			return write_catalogue("docs/sample-models.md")
		}
	case "check-assets":
		if len(rest) == 0 {
			return inspect.run()
		}
	case "ansi-to-png":
		if len(rest) == 2 {
			return decode.to_png(rest[0], rest[1], 4)
		}
		if len(rest) == 3 {
			scale, ok := strconv.parse_int(rest[2], 10)
			if ok && scale >= 1 && scale <= decode.MAX_SCALE {
				return decode.to_png(rest[0], rest[1], scale)
			}

			fmt.eprintfln("tools: SCALE must be from 1 to %d", decode.MAX_SCALE)
			return false
		}
	case "terminal-check":
		if len(rest) <= 1 {
			return termcheck.run(rest[0] if len(rest) == 1 else "")
		}
	}

	fmt.eprintln(USAGE)
	return false
}
