package window

// Applying what was chosen by hand in an earlier run, and keeping what is chosen now.

import "src:app/cli"
import "src:app/window/prefs"
import "vendor:sdl3"

// Uses them, but for what the arguments say about this run.
@(private)
preferences_apply :: proc(d: ^State, p: prefs.Preferences) {
	d.kept = p
	d.view.fly_speed = p.fly_speed
	d.settings = {
		backdrop = p.backdrop,
		overlay  = p.overlay,
		toggles  = p.toggles - forced_off(d.options),
	}
}

// What the arguments switch off for this run.
@(private = "file")
forced_off :: proc(options: cli.Options) -> (toggles: prefs.Toggles) {
	if options.hard_shadows {
		toggles += {.Soft_Shadows}
	}
	if options.no_antialias {
		toggles += {.Antialias}
	}
	return
}

// What is chosen now. What only the arguments asked for stays as it was kept.
@(private)
preferences_now :: proc(d: ^State) -> prefs.Preferences {
	s := &d.settings
	p := prefs.Preferences {
		quality   = d.quality,
		// A panorama shows the sky for as long as it is there.
		backdrop  = s.backdrop,
		overlay   = s.overlay,
		// What only the arguments switched off stays as it was kept.
		toggles   = s.toggles + (forced_off(d.options) - s.toggles) & d.kept.toggles,
		fly_speed = d.view.fly_speed,
		size      = d.kept.size,
		maximized = d.kept.maximized,
	}
	if panorama, lit := d.content.panorama.?; lit {
		p.backdrop = panorama.former_backdrop
	}

	flags := sdl3.GetWindowFlags(d.display.window)
	width, height: i32
	if .FULLSCREEN in flags || d.options.mode.(cli.Window_Mode).size != nil {
		return p
	}

	p.maximized = .MAXIMIZED in flags
	if !p.maximized && sdl3.GetWindowSize(d.display.window, &width, &height) {
		p.size = {int(width), int(height)}
	}
	return p
}
