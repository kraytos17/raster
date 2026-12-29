package prefs

// What was chosen by hand and holds for the next start too, kept as a text file: a name
// and its value on each line. A run with a frame limit neither reads nor writes it, so
// that it is always the same.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "src:app/desktop"
import "src:app/window/nav"
import backdrops "src:backdrop"
import "src:logs"

Preferences :: struct {
	quality:   Quality,
	backdrop:  backdrops.Style,
	overlay:   Overlay,
	toggles:   Toggles,
	fly_speed: f32,
	size:      [2]int, // of the window, neither maximized nor fullscreen
	maximized: bool,
}

DEFAULT :: Preferences {
	toggles   = {.Floor, .Soft_Shadows, .Environment, .Antialias, .Supersample, .Turntable},
	fly_speed = 1,
}

// A larger window than this was not made by hand.
@(private = "file")
MOST_SIDE :: 16384

// In the temporary allocator.
text :: proc(preferences: Preferences) -> string {
	p := preferences
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintln(&b, "# Choices made in the window, written when it closes. Delete the file")
	fmt.sbprintln(&b, "# to start over.")
	fmt.sbprintfln(&b, "quality %s", QUALITIES[p.quality].name)
	fmt.sbprintfln(&b, "backdrop %v", p.backdrop)
	fmt.sbprintfln(&b, "overlay %v", p.overlay)
	fmt.sbprintfln(&b, "fly_speed %.3f", p.fly_speed)
	if p.size != {} {
		fmt.sbprintfln(&b, "size %dx%d", p.size.x, p.size.y)
	}
	for info, toggle in TOGGLES {
		fmt.sbprintfln(&b, "%s %s", info.key, "on" if toggle in p.toggles else "off")
	}

	fmt.sbprintfln(&b, "maximized %s", "on" if p.maximized else "off")
	return strings.to_string(b)
}

// Lines that cannot be read keep the default, with a word in the log: the file may be of
// another version.
parse :: proc(text: string) -> Preferences {
	p := DEFAULT
	rest := text
	lines: for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		if trimmed == "" || trimmed[0] == '#' {
			continue
		}

		name, _, value := strings.partition(trimmed, " ")
		value = strings.trim_space(value)
		ok := false
		switch name {
		case "quality":
			for info, quality in QUALITIES {
				if info.name == value {
					p.quality, ok = quality, true
				}
			}
		case "backdrop":
			style: backdrops.Style
			if style, ok = reflect.enum_from_name(backdrops.Style, value); ok {
				p.backdrop = style
			}
		case "overlay":
			overlay: Overlay
			if overlay, ok = reflect.enum_from_name(Overlay, value); ok {
				p.overlay = overlay
			}
		case "fly_speed":
			speed: f32
			if speed, ok = strconv.parse_f32(value); ok && speed > 0 {
				p.fly_speed = nav.fly_speed(speed, 0)
			} else {
				ok = false
			}
		case "size":
			wide, _, high := strings.partition(value, "x")
			width, width_ok := strconv.parse_int(wide, 10)
			height, height_ok := strconv.parse_int(high, 10)
			ok =
				width_ok &&
				height_ok &&
				width >= desktop.MIN_WIDTH &&
				height >= desktop.MIN_HEIGHT &&
				max(width, height) <= MOST_SIDE
			if ok {
				p.size = {width, height}
			}
		case "maximized":
			if ok = value == "on" || value == "off"; ok {
				p.maximized = value == "on"
			}
		case:
			for info, toggle in TOGGLES {
				if info.key == name && (value == "on" || value == "off") {
					ok = true
					if value == "on" {
						p.toggles += {toggle}
					} else {
						p.toggles -= {toggle}
					}
				}
			}
		}
		if !ok {
			logs.info(.App, "window settings: %q is not understood and ignored", trimmed)
		}
	}
	return p
}

// "" without a directory for it. In the temporary allocator.
path :: proc() -> string {
	base, err := os.user_config_dir(context.temp_allocator)
	if err != nil || base == "" {
		logs.info(.App, "no directory for settings (%v), they are not kept", err)
		return ""
	}
	return fmt.tprintf("%s/raster-odin/window.txt", base)
}

load :: proc(from: string) -> Preferences {
	data, err := os.read_entire_file(from, context.temp_allocator)
	if err != nil {
		if err != .Not_Exist {
			logs.info(.App, "the window settings %q cannot be read: %v", from, err)
		}
		return DEFAULT
	}

	logs.debug(.App, "window settings from %q", from)
	return parse(string(data))
}

// Put in place when complete, so that no other window reads half of it.
save :: proc(to: string, preferences: Preferences) -> bool {
	directory := filepath.dir(to)
	if err := os.make_directory_all(directory); err != nil && err != .Exist {
		logs.info(.App, "settings are not kept, cannot create %q: %v", directory, err)
		return false
	}

	partial := fmt.tprintf("%s.%d", to, os.get_pid())
	written := text(preferences)
	err := os.write_entire_file(partial, transmute([]byte)written)
	if err == nil {
		err = os.rename(partial, to)
	}
	if err != nil {
		os.remove(partial)
		logs.info(.App, "settings are not kept, cannot write %q: %v", to, err)
		return false
	}
	return true
}
