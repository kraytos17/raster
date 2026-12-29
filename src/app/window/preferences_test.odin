package window

import "core:testing"
import "src:app/cli"
import "src:app/window/prefs"
import backdrops "src:backdrop"

// What only the arguments switch off for one run is not kept, a choice by hand is.
@(test)
test_arguments_do_not_become_preferences :: proc(t: ^testing.T) {
	d := new(State)
	defer free(d)
	d.options = cli.Options {
		hard_shadows = true,
		no_antialias = true,
		mode = cli.Window_Mode{size = [2]int{640, 480}},
	}
	kept := prefs.DEFAULT
	kept.size = {900, 700}
	preferences_apply(d, kept)
	asked_off := prefs.Toggles{.Soft_Shadows, .Antialias}
	testing.expect(t, d.settings.toggles & asked_off == {}, "as asked for")
	testing.expect_value(t, preferences_now(d), kept)

	d.settings.toggles -= {.Floor}
	d.settings.backdrop = .Sky
	d.content.panorama = Panorama_Light {
		former_backdrop = .Night,
	}
	now := preferences_now(d)
	testing.expect(t, .Floor not_in now.toggles, "chosen by hand")
	testing.expect_value(t, now.backdrop, backdrops.Style.Night)
}
