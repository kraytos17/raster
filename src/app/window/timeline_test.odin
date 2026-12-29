package window

import "core:testing"
import "src:app/window/content"
import "src:gltf"
import "vendor:sdl3"

// A model with one animation of two seconds, shown for a second.
@(private = "file")
Animated :: struct {
	d:      State,
	model:  content.Model,
	rig:    gltf.Skin_Rig,
	shared: gltf.Rig_Shared,
	anims:  [1]gltf.Animation,
}

@(private = "file")
animated :: proc() -> ^Animated {
	a := new(Animated, context.temp_allocator)
	a.anims[0].duration = 2
	a.shared.anims = a.anims[:]
	a.rig.shared = &a.shared
	context.allocator = context.temp_allocator
	sub: gltf.Submesh
	append(&sub.parts, gltf.Anim_Part{rig = &a.rig})
	append(&a.model.assets.submeshes, sub)
	a.d.content.model = &a.model
	a.d.playback.clips, a.d.playback.time = 1, 1
	return a
}

@(private = "file")
near :: proc(a, b: f32) -> bool {
	return abs(a - b) < 1e-4
}

@(private = "file")
press :: proc(d: ^State, key: sdl3.Keycode, shift := false) {
	event: sdl3.Event
	event.type = .KEY_DOWN
	event.key.key = key
	event.key.mod = sdl3.KMOD_LSHIFT if shift else {}
	handle_event(d, event)
}

@(test)
test_animation_time_follows_speed_and_repeats :: proc(t: ^testing.T) {
	d := &animated().d
	animation_advance(d, 0.5)
	testing.expect(t, near(d.playback.time, 1.5), "normal speed")
	press(d, sdl3.K_PAGEDOWN)
	take_up(d)
	animation_advance(d, 0.5)
	testing.expectf(t, near(d.playback.time, 1.75), "half: %v", d.playback.time)
	press(d, sdl3.K_PAGEUP)
	press(d, sdl3.K_PAGEUP)
	take_up(d)
	animation_advance(d, 0.25)
	testing.expectf(t, near(d.playback.time, 0.25), "double, past the end: %v", d.playback.time)
	for _ in 0 ..< 20 {
		press(d, sdl3.K_PAGEUP)
	}
	testing.expect_value(t, animation_rate(d.playback), 4)
	for _ in 0 ..< 20 {
		press(d, sdl3.K_PAGEDOWN)
	}
	testing.expect_value(t, animation_rate(d.playback), 0.1)
}

// Lets a new speed be taken up, leaving the time where it was.
@(private = "file")
take_up :: proc(d: ^State) {
	time := d.playback.time
	for _ in 0 ..< 60 {
		animation_advance(d, 1.0 / 60)
	}
	d.playback.time = time
}

// Pausing and playing again slow down and pick up over several pictures, none of them a
// jump, and a new speed is taken up the same way.
@(test)
test_playing_runs_down_and_picks_up :: proc(t: ^testing.T) {
	d := &animated().d
	d.playback.time = 0
	FRAME :: f32(1.0 / 60)
	advance :: proc(d: ^State) -> (moved: f32) {
		before := d.playback.time
		animation_advance(d, FRAME)
		return wrap_time(d.playback.time - before, 2)
	}

	press(d, sdl3.K_SPACE)
	last := FRAME
	frames := 0
	for animation_running(d) {
		step := advance(d)
		testing.expect(t, step <= last + 1e-5 && last - step < 0.2 * FRAME, "slows evenly")
		last = step
		frames += 1
	}
	testing.expectf(t, frames > 15 && last < 0.05 * FRAME, "%d frames, then %v", frames, last)
	testing.expect(t, near(advance(d), 0), "stopped")

	press(d, sdl3.K_SPACE)
	last = 0
	for _ in 0 ..< 30 {
		step := advance(d)
		testing.expect(t, step >= last - 1e-5 && step - last < 0.2 * FRAME, "picks up evenly")
		last = step
	}
	testing.expect(t, near(last, FRAME), "at full speed")

	press(d, sdl3.K_PAGEUP)
	testing.expect(t, advance(d) < 1.1 * FRAME, "not twice as fast at once")
}

@(test)
test_animation_steps_pause_and_go_round :: proc(t: ^testing.T) {
	d := &animated().d
	d.playback.time = 0
	press(d, sdl3.K_LEFT, true)
	testing.expect(t, near(d.playback.time, 2 - 1.0 / 30), "back over the start")
	testing.expect(t, d.playback.paused && d.playback.moved, "paused and drawn")
	testing.expect(t, d.loading.model == nil, "not another model")
	press(d, sdl3.K_RIGHT, true)
	testing.expectf(
		t,
		near(wrap_time(d.playback.time + 1, 2), 1),
		"and forward: %v",
		d.playback.time,
	)
	animation_advance(d, 1)
	testing.expect(t, near(wrap_time(d.playback.time + 1, 2), 1), "stands still")
}

@(test)
test_dragging_the_bar_moves_the_time :: proc(t: ^testing.T) {
	d := &animated().d
	d.playback.area, d.playback.bar = {0, 0, 200, 40}, {50, 30, 100, 6}
	mouse :: proc(d: ^State, type: sdl3.EventType, x, y: f32) {
		event: sdl3.Event
		event.type = type
		if type == .MOUSE_MOTION {
			event.motion.x, event.motion.y, event.motion.state = x, y, {.LEFT}
		} else {
			event.button.x, event.button.y, event.button.button = x, y, sdl3.BUTTON_LEFT
		}
		handle_event(d, event)
	}

	d.frame.now_ns = 5
	mouse(d, .MOUSE_BUTTON_DOWN, 75, 32)
	testing.expectf(t, near(d.playback.time, 0.5), "a quarter: %v", d.playback.time)
	animation_advance(d, 1)
	testing.expect(t, near(d.playback.time, 0.5), "held")
	mouse(d, .MOUSE_MOTION, 125, 400)
	testing.expect(t, near(d.playback.time, 1.5), "follows outside the bar")
	mouse(d, .MOUSE_MOTION, 900, 32)
	testing.expect(t, d.playback.time < 2 && d.playback.time > 1.99, "stops at the end")
	testing.expect(t, d.view.orbit.goal.yaw == 0 && d.view.input_ns == 0, "the view stays")
	mouse(d, .MOUSE_BUTTON_UP, 900, 32)
	d.playback.time = 0
	animation_advance(d, 1)
	testing.expect(t, near(d.playback.time, 1), "plays on")

	mouse(d, .MOUSE_BUTTON_DOWN, 20, 8)
	mouse(d, .MOUSE_BUTTON_UP, 20, 8)
	testing.expect(t, d.playback.paused && near(d.playback.time, 1), "a click above pauses")
	mouse(d, .MOUSE_BUTTON_DOWN, 300, 8)
	testing.expect_value(t, d.view.input_ns, 5) // beside it the view is grabbed
}
