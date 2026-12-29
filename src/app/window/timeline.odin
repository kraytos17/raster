package window

// Playing the model's animation by hand: pause, speed, single steps, and a bar to drag
// through it.

import "core:fmt"
import "core:math"
import "src:app/window/ui"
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

// What a mouse button that went down on the timeline does until it is let go.
@(private)
Drag :: enum {
	None,
	Held, // nothing: it is only not the view's
	Scrubbing, // drags the time, which stands still otherwise
}

// The model's animation as it is played.
@(private)
Playback :: struct {
	time:        f32, // seconds into the animation
	clip, clips: int, // of the model
	paused:      bool,
	rate:        int, // steps of RATES from the normal one
	// Zero for both is the steady state of playing.
	held:        f32, // how far playing has run down, 1 = stopped
	lag:         f32, // what is still to be shed of the speed before
	drag:        Drag,
	moved:       bool, // the time was changed by hand since the last frame
	// Where it was last drawn, in pixels; empty while it is not shown.
	area, bar:   [4]f32, // x, y, width and height
}

@(private)
animation_rate :: proc(playback: Playback) -> f32 {
	return RATES[NORMAL_RATE + playback.rate]
}

// Seconds the animation shown takes, 0 for none.
@(private)
animation_duration :: proc(d: ^State) -> f32 {
	for sub in d.content.model.assets.submeshes {
		for part in sub.parts {
			if d.playback.clip < len(part.rig.anims) {
				return part.rig.anims[d.playback.clip].duration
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
	return d.playback.clips > 0 && (!d.playback.paused || d.playback.held < 1)
}

// Lets the time go on by `dt` seconds, unless something holds it.
@(private)
animation_advance :: proc(d: ^State, dt: f32) {
	if d.playback.clips == 0 || d.playback.drag == .Scrubbing {
		return
	}

	playback := &d.playback
	change := dt / RAMP if d.playback.paused else -dt / RAMP
	playback.held = clamp(playback.held + change, 0, 1)
	flow := 1 - math.smoothstep(f32(0), 1, playback.held)
	rate := animation_rate(playback^) + playback.lag
	playback.lag *= math.exp(-RATE_EASE * dt)
	if abs(playback.lag) < 0.005 {
		playback.lag = 0
	}
	d.playback.time = wrap_time(d.playback.time + dt * flow * rate, animation_duration(d))
}

@(private)
animation_pause :: proc(d: ^State) {
	if d.playback.clips == 0 {
		toast(d, "this model has no animation, T stops the turntable")
		return
	}

	d.playback.paused = !d.playback.paused
	toast(d, "animation %s", "paused" if d.playback.paused else "playing")
}

// One step forward or back, and paused there.
@(private)
animation_step :: proc(d: ^State, direction: f32) {
	if d.playback.clips == 0 {
		toast(d, "this model has no animation")
		return
	}

	// A step is exact: nothing runs on from before it.
	d.playback.paused, d.playback.held = true, 1
	d.playback.time = wrap_time(d.playback.time + direction * STEP, animation_duration(d))
	d.playback.moved = true
}

@(private)
animation_speed :: proc(d: ^State, change: int) {
	if d.playback.clips == 0 {
		toast(d, "this model has no animation")
		return
	}

	last := len(RATES) - 1 - NORMAL_RATE
	before := animation_rate(d.playback)
	d.playback.rate = clamp(d.playback.rate + change, -NORMAL_RATE, last)
	d.playback.lag += before - animation_rate(d.playback)
	toast(d, "animation speed ×%v", animation_rate(d.playback))
}

@(private = "file")
scrub :: proc(d: ^State, x: f32) {
	bar := d.playback.bar
	duration := animation_duration(d)
	if bar.z <= 0 || duration <= 0 {
		return
	}

	// The very end is the start again.
	share := clamp((x - bar.x) / bar.z, 0, 0.9999)
	d.playback.time = share * duration
	d.playback.moved = true
}

// Takes what the mouse does on the bar. False leaves the event to the view.
@(private)
timeline_event :: proc(d: ^State, event: sdl3.Event) -> bool {
	playback := &d.playback
	if playback.drag != .None {
		#partial switch event.type {
		case .MOUSE_MOTION:
			if playback.drag == .Scrubbing {
				scrub(d, pointer_pixels(d, event.motion.x, event.motion.y).x)
			}
			return true
		case .MOUSE_BUTTON_UP:
			playback.drag = .None
			return true
		case .MOUSE_BUTTON_DOWN:
			return true
		}
	}
	if event.type != .MOUSE_BUTTON_DOWN || is_flying(d) {
		return false
	}

	at := pointer_pixels(d, event.button.x, event.button.y)
	if !ui.inside(playback.area, at) {
		return false
	}

	playback.drag = .Held
	if event.button.button != sdl3.BUTTON_LEFT {
		return true
	}
	// The bar is thin: everything from a little above it on counts.
	if at.y >= playback.bar.y - playback.bar.w {
		playback.drag = .Scrubbing
		scrub(d, at.x)
	} else {
		animation_pause(d)
	}
	return true
}

// Beside the frame rate, over the hints, which take `below`. Returns how far up from the
// bottom of the window it reaches, 0 where there is no room.
@(private)
draw_timeline :: proc(hud: ^ui.Canvas, d: ^State, below, beside: f32) -> f32 {
	WIDTH :: 372
	LEAST_WIDTH :: 180
	BAR :: 6

	s := hud.scale
	w := min(WIDTH * s, hud.width - beside - ui.MARGIN * s)
	if w < LEAST_WIDTH * s {
		return 0
	}

	pad := ui.PAD * s
	small := ui.text_size(hud.fonts, .Small, "x")
	h := 2 * pad + small.y + ui.GROUP_GAP * s + BAR * s
	x, y := hud.width - w - ui.MARGIN * s, hud.height - below - h - ui.MARGIN * s
	ui.card(hud, x, y, w, h)

	left, right := x + pad, x + w - pad
	duration := animation_duration(d)
	time := fmt.tprintf("%.2f / %.2f s", d.playback.time, duration)
	if d.playback.rate != 0 {
		time = fmt.tprintf("%s  ×%v", time, animation_rate(d.playback))
	}

	name := fmt.tprintf("animation %d of %d", d.playback.clip + 1, d.playback.clips)
	if d.playback.paused {
		name = fmt.tprintf("%s, paused", name)
	}

	// The time matters more where there is no room for both.
	room := int((right - left) / max(small.x, 1)) - len(time) - 1
	ui.draw_text(hud.fonts, .Small, left, y + pad, ui.shortened(name, max(room, 4)), ui.TEXT)
	ui.draw_right(hud, .Small, right, y + pad, time, ui.DIM)

	bar := [4]f32{left, y + pad + small.y + ui.GROUP_GAP * s, right - left, BAR * s}
	ui.rounded_rect(hud.renderer, bar.x, bar.y, bar.z, bar.w, bar.w / 2, ui.KEYCAP)
	if duration > 0 {
		at := bar.z * clamp(d.playback.time / duration, 0, 1)
		if at > bar.w {
			ui.rounded_rect(hud.renderer, bar.x, bar.y, at, bar.w, bar.w / 2, ui.ACCENT)
		}

		knob := 2 * bar.w
		knob_x := clamp(bar.x + at - knob / 2, bar.x, bar.x + bar.z - knob)
		ui.rounded_rect(hud.renderer, knob_x, bar.y - bar.w / 2, knob, knob, knob / 2, ui.TEXT)
	}

	d.playback.area, d.playback.bar = {x, y, w, h}, bar
	return hud.height - y
}
