package window

// Playing the model's animation by hand: pause, speed, single steps, and a bar to drag
// through it.

import "core:fmt"
import "core:math"
import "vendor:sdl3"

@(private = "file", rodata)
RATES := [?]f32{0.1, 0.25, 0.5, 1, 2, 4}

@(private = "file")
NORMAL_RATE :: 3 // of RATES

// What a single step moves by, in seconds.
@(private = "file")
STEP :: 1.0 / 30

// How long playing takes to run down after a pause, and to get going again.
@(private = "file")
RAMP :: 0.35

// How fast a new speed is taken up.
@(private = "file")
RATE_EASE :: 10

@(private)
Timeline :: struct {
	rate:      int, // steps of RATES from the normal one
	// Zero for both is the steady state of playing.
	held:      f32, // how far playing has run down, 1 = stopped
	lag:       f32, // what is still to be shed of the speed before
	pressed:   bool, // a mouse button went down on it and is still held
	scrubbing: bool, // and drags the time, which stands still otherwise
	moved:     bool, // the time was changed by hand since the last frame
	// Where it was last drawn, in pixels; empty while it is not shown.
	area, bar: [4]f32, // x, y, width and height
}

@(private)
animation_rate :: proc(timeline: Timeline) -> f32 {
	return RATES[NORMAL_RATE + timeline.rate]
}

// Seconds the animation shown takes, 0 for none.
@(private)
animation_duration :: proc(d: ^State) -> f32 {
	for sub in d.model.assets.submeshes {
		for part in sub.parts {
			if d.anim_index < len(part.rig.anims) {
				return part.rig.anims[d.anim_index].duration
			}
		}
	}
	return 0
}

// `time` within an animation that repeats.
@(private)
wrap_time :: proc(time, duration: f32) -> f32 {
	if duration <= 0 {
		return time
	}

	wrapped := math.mod(time, duration)
	return wrapped + duration if wrapped < 0 else wrapped
}

// Whether the time goes on, which for a moment it still does after a pause.
@(private)
animation_running :: proc(d: ^State) -> bool {
	return d.anim_count > 0 && (!d.settings.paused || d.timeline.held < 1)
}

// Lets the time go on by `dt` seconds, unless something holds it.
@(private)
animation_advance :: proc(d: ^State, dt: f32) {
	if d.anim_count == 0 || d.timeline.scrubbing {
		return
	}

	timeline := &d.timeline
	change := dt / RAMP if d.settings.paused else -dt / RAMP
	timeline.held = clamp(timeline.held + change, 0, 1)
	flow := 1 - math.smoothstep(f32(0), 1, timeline.held)
	rate := animation_rate(timeline^) + timeline.lag
	timeline.lag *= math.exp(-RATE_EASE * dt)
	if abs(timeline.lag) < 0.005 {
		timeline.lag = 0
	}
	d.anim_time = wrap_time(d.anim_time + dt * flow * rate, animation_duration(d))
}

@(private)
animation_pause :: proc(d: ^State) {
	if d.anim_count == 0 {
		toast(d, "this model has no animation, T stops the turntable")
		return
	}

	d.settings.paused = !d.settings.paused
	toast(d, "animation %s", "paused" if d.settings.paused else "playing")
}

// One step forward or back, and paused there.
@(private)
animation_step :: proc(d: ^State, direction: f32) {
	if d.anim_count == 0 {
		toast(d, "this model has no animation")
		return
	}

	// A step is exact: nothing runs on from before it.
	d.settings.paused, d.timeline.held = true, 1
	d.anim_time = wrap_time(d.anim_time + direction * STEP, animation_duration(d))
	d.timeline.moved = true
}

@(private)
animation_speed :: proc(d: ^State, change: int) {
	if d.anim_count == 0 {
		toast(d, "this model has no animation")
		return
	}

	last := len(RATES) - 1 - NORMAL_RATE
	before := animation_rate(d.timeline)
	d.timeline.rate = clamp(d.timeline.rate + change, -NORMAL_RATE, last)
	d.timeline.lag += before - animation_rate(d.timeline)
	toast(d, "animation speed ×%v", animation_rate(d.timeline))
}

@(private = "file")
scrub :: proc(d: ^State, x: f32) {
	bar := d.timeline.bar
	duration := animation_duration(d)
	if bar.z <= 0 || duration <= 0 {
		return
	}

	// The very end is the start again.
	share := clamp((x - bar.x) / bar.z, 0, 0.9999)
	d.anim_time = share * duration
	d.timeline.moved = true
}

// Takes what the mouse does on the bar. False leaves the event to the view.
@(private)
timeline_event :: proc(d: ^State, event: sdl3.Event) -> bool {
	timeline := &d.timeline
	if timeline.pressed {
		#partial switch event.type {
		case .MOUSE_MOTION:
			if timeline.scrubbing {
				scrub(d, pointer_pixels(d, event.motion.x, event.motion.y).x)
			}
			return true
		case .MOUSE_BUTTON_UP:
			timeline.pressed, timeline.scrubbing = false, false
			return true
		case .MOUSE_BUTTON_DOWN:
			return true
		}
	}
	if event.type != .MOUSE_BUTTON_DOWN || d.flying {
		return false
	}

	at := pointer_pixels(d, event.button.x, event.button.y)
	if !inside(timeline.area, at) {
		return false
	}

	timeline.pressed = true
	if event.button.button != sdl3.BUTTON_LEFT {
		return true
	}
	// The bar is thin: everything from a little above it on counts.
	if at.y >= timeline.bar.y - timeline.bar.w {
		timeline.scrubbing = true
		scrub(d, at.x)
	} else {
		animation_pause(d)
	}
	return true
}

// Beside the frame rate, over the hints, which take `below`. Returns how far up from the
// bottom of the window it reaches, 0 where there is no room.
@(private)
draw_timeline :: proc(hud: ^Hud, d: ^State, below, beside: f32) -> f32 {
	WIDTH :: 372
	LEAST_WIDTH :: 180
	BAR :: 6

	s := hud.scale
	w := min(WIDTH * s, hud.width - beside - MARGIN * s)
	if w < LEAST_WIDTH * s {
		return 0
	}

	pad := PAD * s
	small := text_size(hud.fonts, .Small, "x")
	h := 2 * pad + small.y + GROUP_GAP * s + BAR * s
	x, y := hud.width - w - MARGIN * s, hud.height - below - h - MARGIN * s
	card(hud, x, y, w, h)

	left, right := x + pad, x + w - pad
	duration := animation_duration(d)
	time := fmt.tprintf("%.2f / %.2f s", d.anim_time, duration)
	if d.timeline.rate != 0 {
		time = fmt.tprintf("%s  ×%v", time, animation_rate(d.timeline))
	}

	name := fmt.tprintf("animation %d of %d", d.anim_index + 1, d.anim_count)
	if d.settings.paused {
		name = fmt.tprintf("%s, paused", name)
	}

	// The time matters more where there is no room for both.
	room := int((right - left) / max(small.x, 1)) - len(time) - 1
	draw_text(hud.fonts, .Small, left, y + pad, shortened(name, max(room, 4)), TEXT)
	draw_right(hud, .Small, right, y + pad, time, DIM)

	bar := [4]f32{left, y + pad + small.y + GROUP_GAP * s, right - left, BAR * s}
	rounded_rect(hud.renderer, bar.x, bar.y, bar.z, bar.w, bar.w / 2, KEYCAP)
	if duration > 0 {
		at := bar.z * clamp(d.anim_time / duration, 0, 1)
		if at > bar.w {
			rounded_rect(hud.renderer, bar.x, bar.y, at, bar.w, bar.w / 2, ACCENT)
		}

		knob := 2 * bar.w
		knob_x := clamp(bar.x + at - knob / 2, bar.x, bar.x + bar.z - knob)
		rounded_rect(hud.renderer, knob_x, bar.y - bar.w / 2, knob, knob, knob / 2, TEXT)
	}

	d.timeline.area, d.timeline.bar = {x, y, w, h}, bar
	return hud.height - y
}
