package resolution

import "core:math"
import "core:slice"
import "core:time"

// Per-axis scale of each level.
@(rodata)
SCALES := [7]f32{1, 0.92, 0.85, 0.78, 0.7, 0.6, 0.5}

// The level of 70 percent, the coarsest one that does not look out of focus.
SHARP_LEVEL :: 4

// Frames per decision.
WINDOW :: 8

// A view unchanged for this long is drawn at full size.
STILL_DELAY :: 150 * time.Millisecond

MAX_FPS :: 60

// Picks a render size that keeps the frame cost within the frame budget.
Scaler :: struct {
	enabled:      bool,
	fixed:        f32, // a scale chosen by hand, 0 = found from the cost
	budget_ms:    f64,
	level:        int,
	coarsest:     int, // the highest level it may drop to
	samples:      [WINDOW]f64,
	sample_count: int,
	other:        Measurement, // at the level before this one
}

// What frames of one size cost. No area: nothing measured.
Measurement :: struct {
	area, cost_ms: f64, // the area as a part of the full one
}

// `target_fps` 0 means uncapped and aims for RESOLUTION_MAX_FPS.
init :: proc(target_fps: int, enabled: bool) -> Scaler {
	fps := min(target_fps, MAX_FPS) if target_fps > 0 else MAX_FPS
	budget := 0.9 * 1000 / f64(fps)
	return {enabled = enabled, budget_ms = budget, coarsest = len(SCALES) - 1}
}

// Aims for another frame rate, starting over at full size.
retarget :: proc(s: ^Scaler, fps: int, coarsest: int) {
	s.budget_ms = 0.9 * 1000 / f64(fps)
	s.coarsest = coarsest
	s.fixed = 0
	reset(s)
}

// Records the cost of one frame drawn at the current level.
record :: proc(s: ^Scaler, cost_ms: f64) {
	if !s.enabled || s.fixed != 0 {
		return
	}

	s.samples[s.sample_count] = cost_ms
	s.sample_count += 1
	if s.sample_count < WINDOW {
		return
	}

	s.sample_count = 0
	slice.sort(s.samples[:])
	median := s.samples[WINDOW / 2]
	here := Measurement{level_area(s.level), median}
	per_area := cost_per_area(here, s.other)
	first, last, limit := 0, s.level, 0.9 * s.budget_ms
	level := s.level
	if median > s.budget_ms {
		first, last, limit = min(s.level + 1, s.coarsest), s.coarsest, s.budget_ms
		level = last
	}
	for candidate in first ..= last {
		if median + (level_area(candidate) - here.area) * per_area <= limit {
			level = candidate
			break
		}
	}
	if level != s.level {
		s.level, s.other = level, here
	}
}

// Back to full size, for something else to draw.
reset :: proc(s: ^Scaler) {
	s.level, s.sample_count, s.other = 0, 0, {}
}

@(private = "file")
level_area :: proc(level: int) -> f64 {
	return f64(SCALES[level] * SCALES[level])
}

// How the cost grows with the area. Geometry costs the same at any size, which
// two sizes tell apart; from one alone all cost counts as per pixel. That
// overestimates larger sizes, which with the margin on scaling up keeps the
// level from oscillating.
@(private = "file")
cost_per_area :: proc(here, other: Measurement) -> f64 {
	highest := here.cost_ms / here.area
	if other.area == 0 || other.area == here.area {
		return highest
	}
	return clamp((other.cost_ms - here.cost_ms) / (other.area - here.area), 0, highest)
}

// Size to draw the next frame at. A `still` view gets the full size, unless a scale
// was chosen by hand.
extent :: proc(s: ^Scaler, full_width, full_height: int, still: bool) -> (width, height: int) {
	scale := s.fixed
	if scale == 0 {
		scale = SCALES[s.level] if s.enabled && !still else 1
	}
	if scale == 1 {
		return full_width, full_height
	}

	width = max(int(math.round(f32(full_width) * scale)), 32)
	height = max(int(math.round(f32(full_height) * scale)), 24)
	return min(width + width & 1, full_width), min(height + height & 1, full_height)
}
