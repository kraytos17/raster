package resolution

import "core:math"
import "core:slice"
import "core:time"
import "src:logs"

// Per-axis scale of each level.
@(rodata)
SCALES := [9]f32{1, 0.92, 0.85, 0.78, 0.7, 0.6, 0.5, 0.42, 0.35}

// The level of 70 percent, the coarsest one that does not look out of focus.
SHARP_LEVEL :: 4

// The level of 50 percent. Coarser ones are only for those who ask for them.
HALF_LEVEL :: 6

// Frames per decision.
WINDOW :: 8

// So many frames settle it if each takes more than URGENT times the budget: waiting
// for all of them would take seconds.
@(private)
FEWEST :: 4

@(private = "file")
URGENT :: 2

// Where not even the coarsest allowed level meets the frame rate, a picture may get
// coarser still to keep up at least one frame for so many.
@(private = "file")
RELUCTANCE :: 2

// A larger size that proved too slow is not tried again for so many decisions, twice
// as long each time it fails anew.
@(private = "file")
FIRST_WAIT :: 4

@(private = "file")
LONGEST_WAIT :: 64

// A larger size held for so many decisions has proved itself.
@(private = "file")
PROVEN :: 16

// A view unchanged for this long is drawn at full size.
STILL_DELAY :: 150 * time.Millisecond

MAX_FPS :: 60

// Picks a render size that keeps the frame cost within the frame budget.
Scaler :: struct {
	enabled:      bool,
	fixed:        f32, // a scale chosen by hand, 0 = found from the cost
	budget_ms:    f64,
	level:        int,
	coarsest:     int, // the highest level it may drop to for the full frame rate
	samples:      [WINDOW]f64,
	sample_count: int,
	other:        Measurement, // at the level before this one
	measured:     bool, // from movement, since the last reset
	// Against going back and forth between two sizes, which shows.
	raised_for:   int, // decisions since it grew, 0 = it did not, or that has proved well
	patience:     int, // decisions to wait after the last time growing failed
	waiting:      int, // decisions left before it may grow
}

// What frames of one size cost. No area: nothing measured.
Measurement :: struct {
	area, cost_ms: f64, // the area as a part of the full one
}

// `target_fps` 0 means uncapped and aims for RESOLUTION_MAX_FPS.
init :: proc(target_fps: int, enabled: bool) -> Scaler {
	fps := min(target_fps, MAX_FPS) if target_fps > 0 else MAX_FPS
	budget := 0.9 * 1000 / f64(fps)
	return {enabled = enabled, budget_ms = budget, coarsest = HALF_LEVEL}
}

// Takes one full size frame of a resting view as a guess of what movement can keep, until
// movement itself has been measured.
estimate :: proc(s: ^Scaler, cost_ms: f64) {
	if !s.enabled || s.fixed != 0 || s.measured {
		return
	}

	s.level = finest_fitting(s, {1, cost_ms}, cost_ms)
	s.sample_count = 0
}

// Aims for another frame rate, going on from the size in use: starting over at full
// size would stall a heavy scene.
retarget :: proc(s: ^Scaler, fps: int, coarsest: int) {
	level := s.level
	if s.fixed != 0 {
		level = 0
		for scale, i in SCALES {
			if scale >= s.fixed {
				level = i
			}
		}
	}

	s.budget_ms = 0.9 * 1000 / f64(fps)
	s.coarsest = coarsest
	s.fixed = 0
	reset(s)
	s.level = min(level, max(coarsest, HALF_LEVEL))
}

// Records the cost of one frame drawn at the current level.
record :: proc(s: ^Scaler, cost_ms: f64) {
	if !s.enabled || s.fixed != 0 {
		return
	}

	s.samples[s.sample_count] = cost_ms
	s.sample_count += 1
	samples := s.samples[:s.sample_count]
	if s.sample_count < WINDOW &&
	   (s.sample_count < FEWEST || slice.min(samples) <= URGENT * s.budget_ms) {
		return
	}

	slice.sort(samples)
	median := samples[len(samples) / 2]
	s.sample_count = 0
	s.measured = true
	here := Measurement{level_area(s.level), median}
	level := finest_fitting(s, here, cost_per_area(here, s.other))
	if s.waiting > 0 {
		s.waiting -= 1
		level = max(level, s.level)
	}
	if s.raised_for > 0 {
		s.raised_for += 1
		if s.raised_for > PROVEN {
			s.raised_for, s.patience = 0, 0
		}
	}
	if level == s.level {
		logs.trace(
			.Scaler,
			"render size stays at %.0f%%: median frame %.1f ms of %d, budget %.1f ms",
			100 * SCALES[level],
			median,
			len(samples),
			s.budget_ms,
		)
		return
	}

	logs.debug(
		.Scaler,
		"render size %.0f%% -> %.0f%% of each side: median frame %.1f ms of %d, budget %.1f ms, coarsest allowed %.0f%%",
		100 * SCALES[s.level],
		100 * SCALES[level],
		median,
		len(samples),
		s.budget_ms,
		100 * SCALES[s.coarsest],
	)
	if level > s.level && s.raised_for > 0 {
		s.patience = clamp(2 * s.patience, FIRST_WAIT, LONGEST_WAIT)
		s.waiting = s.patience
	}

	s.raised_for = 1 if level < s.level else 0
	s.level, s.other = level, here
}

// The finest level within the budget, or beyond the coarsest allowed one the finest
// within a longer one.
@(private = "file")
finest_fitting :: proc(s: ^Scaler, here: Measurement, per_area: f64) -> int {
	last := max(s.coarsest, HALF_LEVEL)
	for level in 0 ..= last {
		limit := s.budget_ms if level < s.coarsest else RELUCTANCE * s.budget_ms
		if s.coarsest == last {
			limit = s.budget_ms
		}
		// A margin before the picture gets larger again.
		if level < s.level {
			limit *= 0.9
		}
		if here.cost_ms + (level_area(level) - here.area) * per_area <= limit {
			return level
		}
	}
	return last
}

// Back to full size, for something else to draw.
reset :: proc(s: ^Scaler) {
	s.level, s.sample_count, s.other, s.measured = 0, 0, {}, false
	s.raised_for, s.patience, s.waiting = 0, 0, 0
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
