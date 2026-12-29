package pacing

// How long frames take: each stage of one, the rate on screen over the last ones,
// and what to say about it.

import "core:math"
import "core:time"

// Where the time of a frame goes.
Stage :: enum {
	Backdrop,
	Shadows, // and animation
	Surfaces,
	Glass, // and what blends over it
	Finish, // tone mapping, bloom and smooth edges
	Upload,
}

@(rodata)
STAGE_NAMES := [Stage]string {
	.Backdrop = "backdrop",
	.Shadows  = "shadows",
	.Surfaces = "surfaces",
	.Glass    = "glass",
	.Finish   = "finish",
	.Upload   = "upload",
}

// Frames the history keeps.
HISTORY_FRAMES :: 240

// How long each of the last moving frames stayed up, in milliseconds, 0 for none.
History :: struct {
	ms:   [HISTORY_FRAMES]f32,
	next: int,
}

Stats :: struct {
	average: [Stage]f32, // milliseconds each takes, on average
	last:    [Stage]f32, // and took in the last frame
	history: History,
	pulse:   Pulse,
}

// Each new frame moves the averages of the stages by this much.
@(private = "file")
STAGE_BLEND :: 0.15

// Counts `ms` spent on a stage, in the averages too unless the frame was not an ordinary
// one.
add_stage :: proc(stats: ^Stats, stage: Stage, ms: f64, averaged: bool) {
	stats.last[stage] += f32(ms)
	if averaged {
		stats.average[stage] += (f32(ms) - stats.average[stage]) * STAGE_BLEND
	}
}

// The time since `start`, which moves on to now.
record_stage :: proc(stats: ^Stats, stage: Stage, start: ^time.Tick, averaged: bool) {
	now := time.tick_now()
	add_stage(stats, stage, time.duration_milliseconds(time.tick_diff(start^, now)), averaged)
	start^ = now
}

// Forgets the history and what was being counted, for another quality.
reset :: proc(stats: ^Stats) {
	stats.history = {}
	pulse_reset(&stats.pulse)
}

history_add :: proc(history: ^History, ms: f32) {
	history.ms[history.next] = ms
	history.next = (history.next + 1) % HISTORY_FRAMES
}

// How long a moving picture stays up, for `fps` on a display of `refresh` Hz: a whole
// number of refreshes, the same for every picture, and no shorter than `fps` asks.
// 0 for no limit.
pace_ns :: proc(refresh: f32, fps: int) -> u64 {
	if fps <= 0 {
		return 0
	}
	if refresh <= 0 {
		return 1_000_000_000 / u64(fps)
	}

	// 59.94 Hz counts as 60.
	refreshes := max(math.ceil(refresh / f32(fps) - 0.02), 1)
	return u64(f64(refreshes) / f64(refresh) * 1e9)
}
