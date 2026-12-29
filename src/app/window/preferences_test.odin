package window

import "core:os"
import "core:strings"
import "core:testing"
import "src:app/cli"

@(test)
test_preferences_come_back_as_they_were_kept :: proc(t: ^testing.T) {
	chosen := Preferences {
		quality   = 2,
		backdrop  = .Night,
		overlay   = .Compact,
		bloom     = true,
		turntable = true,
		fly_speed = 0.5,
		size      = {900, 700},
		maximized = true,
	}
	for kept in ([]Preferences{DEFAULT_PREFERENCES, chosen}) {
		testing.expect_value(t, preferences_parse(preferences_text(kept)), kept)
	}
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
		p := preferences_parse(strings.concatenate({line, "\nbloom on\n"}, context.temp_allocator))
		want := DEFAULT_PREFERENCES
		want.bloom = true
		testing.expectf(t, p == want, "%q: %v", line, p)
	}
}

@(test)
test_preferences_file_is_made_with_its_directory :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer remove_dir(dir)
	path, _ := os.join_path({dir, "new", "window.txt"}, context.temp_allocator)
	testing.expect_value(t, preferences_load(path), DEFAULT_PREFERENCES)

	kept := DEFAULT_PREFERENCES
	for bloom in ([]bool{true, false}) {
		kept.bloom = bloom
		testing.expect(t, preferences_save(path, kept), "written")
		testing.expect_value(t, preferences_load(path), kept)
	}
}

// What only the arguments switch off for one run is not kept, a choice by hand is.
@(test)
test_arguments_do_not_become_preferences :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	d.options = cli.Options {
		hard_shadows = true,
		no_antialias = true,
		mode         = cli.Window_Mode{size = [2]int{640, 480}},
	}
	kept := DEFAULT_PREFERENCES
	kept.size = {900, 700}
	preferences_apply(d, kept)
	testing.expect(t, !d.settings.soft_shadows && !d.settings.antialias, "as asked for")
	testing.expect_value(t, preferences_now(d), kept)

	d.settings.floor = false
	d.settings.backdrop, d.former_backdrop, d.has_sky = .Sky, .Night, true
	now := preferences_now(d)
	testing.expect(t, !now.floor, "chosen by hand")
	testing.expect_value(t, now.backdrop, d.former_backdrop)
}
