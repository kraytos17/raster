package prefs

import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_preferences_come_back_as_they_were_kept :: proc(t: ^testing.T) {
	chosen := Preferences {
		quality   = .Fastest_120,
		backdrop  = .Night,
		overlay   = .Compact,
		toggles   = {.Bloom, .Turntable},
		fly_speed = 0.5,
		size      = {900, 700},
		maximized = true,
	}
	for kept in ([]Preferences{DEFAULT, chosen}) {
		testing.expect_value(t, parse(text(kept)), kept)
	}
}

// The file is read by other versions too: its bytes are a contract.
@(test)
test_default_preferences_text_is_stable :: proc(t: ^testing.T) {
	want :=
		"# Choices made in the window, written when it closes. Delete the file\n# to start over.\n" +
		"quality sharp, 30 fps\nbackdrop Studio\noverlay Full\nfly_speed 1.000\n" +
		"floor on\nsoft_shadows on\nenvironment on\nocclusion off\nbloom off\nantialias on\n" +
		"supersample on\nturntable on\nmaximized off\n"
	testing.expect_value(t, text(DEFAULT), want)
}

// One bad line costs only itself.
@(test)
test_preferences_ignore_what_they_cannot_read :: proc(t: ^testing.T) {
	bad := []string {
		"quality perfect",
		"overlay",
		"backdrop 7",
		"fly_speed -1",
		"fly_speed nan",
		"size 10x10",
		"size 900",
		"size 99999x900",
		"floor maybe",
		"unheard of",
		"",
	}
	for line in bad {
		p := parse(strings.concatenate({line, "\nbloom on\n"}, context.temp_allocator))
		want := DEFAULT
		want.toggles += {.Bloom}
		testing.expectf(t, p == want, "%q: %v", line, p)
	}
}

@(test)
test_preferences_file_is_made_with_its_directory :: proc(t: ^testing.T) {
	dir, dir_err := os.make_directory_temp("", "raster-prefs-*", context.temp_allocator)
	testing.expect(t, dir_err == nil, "temporary directory")
	defer os.remove_all(dir)
	path, _ := os.join_path({dir, "new", "window.txt"}, context.temp_allocator)
	testing.expect_value(t, load(path), DEFAULT)

	kept := DEFAULT
	for bloom in ([]bool{true, false}) {
		if bloom {
			kept.toggles += {.Bloom}
		} else {
			kept.toggles -= {.Bloom}
		}
		testing.expect(t, save(path, kept), "written")
		testing.expect_value(t, load(path), kept)
	}
}
