package logs

import "core:strings"

// The least level that is let through, by area. Off lets nothing through.
Filter :: [Area]Level

@(private, rodata)
LEVEL_NAMES := [Level]string {
	.Trace   = "trace",
	.Debug   = "debug",
	.Info    = "info",
	.Warning = "warning",
	.Error   = "error",
	.Fatal   = "fatal",
	.Off     = "off",
}

// In capitals, to stand out in a file.
@(private, rodata)
LEVEL_MARKS := [Level]string {
	.Trace   = "TRACE",
	.Debug   = "DEBUG",
	.Info    = "INFO",
	.Warning = "WARNING",
	.Error   = "ERROR",
	.Fatal   = "FATAL",
	.Off     = "OFF",
}

@(private, rodata)
AREA_NAMES := [Area]string {
	.App         = "app",
	.Window      = "window",
	.Input       = "input",
	.Load        = "load",
	.Gltf        = "gltf",
	.Image       = "image",
	.Material    = "material",
	.Environment = "environment",
	.Mesh        = "mesh",
	.Lod         = "lod",
	.Render      = "render",
	.Shadow      = "shadow",
	.Scaler      = "scaler",
	.Terminal    = "terminal",
	.Machine     = "machine",
	.Sdl         = "sdl",
}

level_name :: proc(level: Level) -> string {
	return LEVEL_NAMES[level]
}

area_name :: proc(area: Area) -> string {
	return AREA_NAMES[area]
}

everything :: proc(level: Level) -> (filter: Filter) {
	for &least in filter {
		least = level
	}
	return filter
}

// Reads levels separated by commas: `LEVEL` for all areas not named, at most once, and
// `AREA=LEVEL`. Areas that neither covers get `fallback`.
parse_filter :: proc(text: string, fallback: Level) -> (filter: Filter, ok: bool) {
	named: bit_set[Area]
	others := fallback
	has_others := false
	rest := text
	for more := true; more; {
		item := rest
		comma := strings.index_byte(rest, ',')
		more = comma >= 0
		if more {
			item, rest = rest[:comma], rest[comma + 1:]
		}

		item = strings.trim_space(item)
		equals := strings.index_byte(item, '=')
		if equals < 0 {
			if has_others {
				return {}, false
			}

			others = parse_level(item) or_return
			has_others = true
			continue
		}

		area := parse_area(strings.trim_space(item[:equals])) or_return
		if area in named {
			return {}, false
		}

		filter[area] = parse_level(strings.trim_space(item[equals + 1:])) or_return
		named += {area}
	}
	for area in Area {
		if area not_in named {
			filter[area] = others
		}
	}
	return filter, true
}

@(private = "file")
parse_level :: proc(text: string) -> (level: Level, ok: bool) {
	if text == "warn" {
		return .Warning, true
	}
	for name, candidate in LEVEL_NAMES {
		if name == text {
			return candidate, true
		}
	}
	return .Off, false
}

@(private = "file")
parse_area :: proc(text: string) -> (area: Area, ok: bool) {
	for name, candidate in AREA_NAMES {
		if name == text {
			return candidate, true
		}
	}
	return .App, false
}
