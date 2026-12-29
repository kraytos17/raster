package window

import "src:app/window/nav"

// Orbits around what is under the pointer from now on, or around the whole model again
// if that is nothing.
@(private)
focus_at :: proc(d: ^State, x, y: f32) {
	size := [2]f32{f32(d.fb.width), f32(d.fb.height)}
	if size.x <= 0 || size.y <= 0 {
		return
	}

	at := pointer_pixels(d, x, y) / size
	assets := &d.content.model.assets
	point, depth, found := nav.surface_at(
		assets.submeshes[:],
		assets.variant_index,
		nav.orbit_camera(d.view.orbit),
		size.x / size.y,
		at,
	)
	if found {
		nav.orbit_focus(&d.view.orbit, point, depth)
		toast(d, "turning around this point, R for all of it")
	} else if d.view.orbit.focused {
		nav.orbit_unfocus(&d.view.orbit)
		toast(d, "turning around the model")
	}
}
