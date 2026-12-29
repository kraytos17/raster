package window

// What was chosen by hand and holds for the next start too, kept as a text file: a name
// and its value on each line. A run with a frame limit neither reads nor writes it, so
// that it is always the same.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "src:app/cli"
import "src:app/desktop"
import backdrops "src:backdrop"
import "src:logs"
import "vendor:sdl3"

@(private)
Preferences :: struct {
	quality:      int, // of QUALITIES
	backdrop:     backdrops.Style,
	overlay:      Overlay,
	floor:        bool,
	soft_shadows: bool,
	environment:  bool,
	occlusion:    bool,
	bloom:        bool,
	antialias:    bool,
	supersample:  bool,
	turntable:    bool,
	fly_speed:    f32,
	size:         [2]int, // of the window, neither maximized nor fullscreen
	maximized:    bool,
}

@(private)
DEFAULT_PREFERENCES :: Preferences {
	floor        = true,
	soft_shadows = true,
	environment  = true,
	antialias    = true,
	supersample  = true,
	turntable    = true,
	fly_speed    = 1,
}

// A larger window than this was not made by hand.
@(private = "file")
MOST_SIDE :: 16384

@(private = "file")
Switch :: struct {
	name:  string,
	value: ^bool,
}

@(private = "file")
switches :: proc(p: ^Preferences) -> [9]Switch {
	return {
		{"floor", &p.floor},
		{"soft_shadows", &p.soft_shadows},
		{"environment", &p.environment},
		{"occlusion", &p.occlusion},
		{"bloom", &p.bloom},
		{"antialias", &p.antialias},
		{"supersample", &p.supersample},
		{"turntable", &p.turntable},
		{"maximized", &p.maximized},
	}
}

// In the temporary allocator.
@(private)
preferences_text :: proc(preferences: Preferences) -> string {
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
	for entry in switches(&p) {
		fmt.sbprintfln(&b, "%s %s", entry.name, "on" if entry.value^ else "off")
	}
	return strings.to_string(b)
}

// Lines that cannot be read keep the default, with a word in the log: the file may be of
// another version.
@(private)
preferences_parse :: proc(text: string) -> Preferences {
	p := DEFAULT_PREFERENCES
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
			for quality, i in QUALITIES {
				if quality.name == value {
					p.quality, ok = i, true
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
				p.fly_speed = fly_speed(speed, 0)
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
		case:
			for entry in switches(&p) {
				if entry.name == name && (value == "on" || value == "off") {
					entry.value^, ok = value == "on", true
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
@(private)
preferences_path :: proc() -> string {
	base, err := os.user_config_dir(context.temp_allocator)
	if err != nil || base == "" {
		logs.info(.App, "no directory for settings (%v), they are not kept", err)
		return ""
	}
	return fmt.tprintf("%s/raster-odin/window.txt", base)
}

@(private)
preferences_load :: proc(path: string) -> Preferences {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		if err != .Not_Exist {
			logs.info(.App, "the window settings %q cannot be read: %v", path, err)
		}
		return DEFAULT_PREFERENCES
	}

	logs.debug(.App, "window settings from %q", path)
	return preferences_parse(string(data))
}

// Put in place when complete, so that no other window reads half of it.
@(private)
preferences_save :: proc(path: string, preferences: Preferences) -> bool {
	directory := filepath.dir(path)
	if err := os.make_directory_all(directory); err != nil && err != .Exist {
		logs.info(.App, "settings are not kept, cannot create %q: %v", directory, err)
		return false
	}

	partial := fmt.tprintf("%s.%d", path, os.get_pid())
	text := preferences_text(preferences)
	err := os.write_entire_file(partial, transmute([]byte)text)
	if err == nil {
		err = os.rename(partial, path)
	}
	if err != nil {
		os.remove(partial)
		logs.info(.App, "settings are not kept, cannot write %q: %v", path, err)
		return false
	}
	return true
}

// Uses them, but for what the arguments say about this run.
@(private)
preferences_apply :: proc(d: ^State, p: Preferences) {
	d.preferences = p
	d.fly_speed = p.fly_speed
	d.settings = {
		backdrop     = p.backdrop,
		overlay      = p.overlay,
		floor        = p.floor,
		soft_shadows = p.soft_shadows && !d.options.hard_shadows,
		environment  = p.environment,
		occlusion    = p.occlusion,
		bloom        = p.bloom,
		antialias    = p.antialias && !d.options.no_antialias,
		supersample  = p.supersample,
		turntable    = p.turntable,
	}
}

// What is chosen now. What only the arguments asked for stays as it was kept.
@(private)
preferences_now :: proc(d: ^State) -> Preferences {
	s := &d.settings
	p := Preferences {
		quality      = d.quality,
		// A panorama shows the sky for as long as it is there.
		backdrop     = d.former_backdrop if d.has_sky else s.backdrop,
		overlay      = s.overlay,
		floor        = s.floor,
		soft_shadows = s.soft_shadows,
		environment  = s.environment,
		occlusion    = s.occlusion,
		bloom        = s.bloom,
		antialias    = s.antialias,
		supersample  = s.supersample,
		turntable    = s.turntable,
		fly_speed    = d.fly_speed,
		size         = d.preferences.size,
		maximized    = d.preferences.maximized,
	}
	if d.options.hard_shadows && !s.soft_shadows {
		p.soft_shadows = d.preferences.soft_shadows
	}
	if d.options.no_antialias && !s.antialias {
		p.antialias = d.preferences.antialias
	}

	flags := sdl3.GetWindowFlags(d.window)
	width, height: i32
	if .FULLSCREEN in flags || d.options.mode.(cli.Window_Mode).size != nil {
		return p
	}

	p.maximized = .MAXIMIZED in flags
	if !p.maximized && sdl3.GetWindowSize(d.window, &width, &height) {
		p.size = {int(width), int(height)}
	}
	return p
}
