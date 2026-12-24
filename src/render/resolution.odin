package render

import "core:math"
import "core:slice"
import "core:time"

// Per-axis scale of each level.
@(rodata)
RESOLUTION_SCALES := [5]f32{1, 0.85, 0.7, 0.6, 0.5}

// Frames per decision.
RESOLUTION_WINDOW :: 8

// A view unchanged for this long is drawn at full size.
RESOLUTION_STILL_DELAY :: 150 * time.Millisecond

RESOLUTION_MAX_FPS :: 60

// Picks a render size that keeps the frame cost within the frame budget.
Resolution_Scaler :: struct {
	enabled:      bool,
	budget_ms:    f64,
	level:        int,
	samples:      [RESOLUTION_WINDOW]f64,
	sample_count: int,
}

// `target_fps` 0 means uncapped and aims for RESOLUTION_MAX_FPS.
resolution_scaler_init :: proc(target_fps: int, enabled: bool) -> Resolution_Scaler {
	fps := min(target_fps, RESOLUTION_MAX_FPS) if target_fps > 0 else RESOLUTION_MAX_FPS
	return {enabled = enabled, budget_ms = 0.9 * 1000 / f64(fps)}
}

// Records the cost of one frame drawn at the current level.
resolution_scaler_record :: proc(s: ^Resolution_Scaler, cost_ms: f64) {
	if !s.enabled {
		return
	}

	s.samples[s.sample_count] = cost_ms
	s.sample_count += 1
	if s.sample_count < RESOLUTION_WINDOW {
		return
	}

	s.sample_count = 0
	slice.sort(s.samples[:])
	median := s.samples[RESOLUTION_WINDOW / 2]
	// Treats all cost as per-pixel, so it overestimates larger sizes. With the
	// margin on scaling up, that keeps the level from oscillating.
	full := median / f64(RESOLUTION_SCALES[s.level] * RESOLUTION_SCALES[s.level])
	first, last, limit := 0, s.level, 0.9 * s.budget_ms
	if median > s.budget_ms {
		first, last, limit = s.level + 1, len(RESOLUTION_SCALES) - 1, s.budget_ms
		s.level = last
	}
	for level in first ..= last {
		if full * f64(RESOLUTION_SCALES[level] * RESOLUTION_SCALES[level]) <= limit {
			s.level = level
			break
		}
	}
}

// Size to draw the next frame at. A `still` view gets the full size.
resolution_scaler_extent :: proc(
	s: ^Resolution_Scaler,
	full_width, full_height: int,
	still: bool,
) -> (
	width, height: int,
) {
	if !s.enabled || still || s.level == 0 {
		return full_width, full_height
	}

	scale := RESOLUTION_SCALES[s.level]
	width = max(int(math.round(f32(full_width) * scale)), 32)
	height = max(int(math.round(f32(full_height) * scale)), 24)
	return min(width + width & 1, full_width), min(height + height & 1, full_height)
}
