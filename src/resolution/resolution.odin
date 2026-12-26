package resolution

import "core:math"
import "core:slice"
import "core:time"

// Per-axis scale of each level.
@(rodata)
SCALES := [5]f32{1, 0.85, 0.7, 0.6, 0.5}

// Frames per decision.
WINDOW :: 8

// A view unchanged for this long is drawn at full size.
STILL_DELAY :: 150 * time.Millisecond

MAX_FPS :: 60

// Picks a render size that keeps the frame cost within the frame budget.
Scaler :: struct {
	enabled:      bool,
	budget_ms:    f64,
	level:        int,
	coarsest:     int, // the highest level it may drop to
	samples:      [WINDOW]f64,
	sample_count: int,
}

// `target_fps` 0 means uncapped and aims for RESOLUTION_MAX_FPS.
init :: proc(target_fps: int, enabled: bool) -> Scaler {
	fps := min(target_fps, MAX_FPS) if target_fps > 0 else MAX_FPS
	budget := 0.9 * 1000 / f64(fps)
	return {enabled = enabled, budget_ms = budget, coarsest = len(SCALES) - 1}
}

// Records the cost of one frame drawn at the current level.
record :: proc(s: ^Scaler, cost_ms: f64) {
	if !s.enabled {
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
	// Treats all cost as per-pixel, so it overestimates larger sizes. With the
	// margin on scaling up, that keeps the level from oscillating.
	full := median / f64(SCALES[s.level] * SCALES[s.level])
	first, last, limit := 0, s.level, 0.9 * s.budget_ms
	if median > s.budget_ms {
		first, last, limit = min(s.level + 1, s.coarsest), s.coarsest, s.budget_ms
		s.level = last
	}
	for level in first ..= last {
		if full * f64(SCALES[level] * SCALES[level]) <= limit {
			s.level = level
			break
		}
	}
}

// Size to draw the next frame at. A `still` view gets the full size.
extent :: proc(s: ^Scaler, full_width, full_height: int, still: bool) -> (width, height: int) {
	if !s.enabled || still || s.level == 0 {
		return full_width, full_height
	}

	scale := SCALES[s.level]
	width = max(int(math.round(f32(full_width) * scale)), 32)
	height = max(int(math.round(f32(full_height) * scale)), 24)
	return min(width + width & 1, full_width), min(height + height & 1, full_height)
}
