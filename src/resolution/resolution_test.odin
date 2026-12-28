package resolution

import "core:testing"

// Feeds `windows` full decision windows of cost `fixed + per_area * area` and
// returns the level after each.
@(private = "file")
drive :: proc(s: ^Scaler, fixed, per_area: f64, windows: int) -> [dynamic]int {
	levels := make([dynamic]int, context.temp_allocator)
	for _ in 0 ..< windows {
		for _ in 0 ..< WINDOW {
			scale := f64(SCALES[s.level])
			record(s, fixed + per_area * scale * scale)
		}
		append(&levels, s.level)
	}
	return levels
}

@(test)
test_resolution_scaler_settles_without_oscillating :: proc(t: ^testing.T) {
	s := init(60, true)
	for level in drive(&s, 0, 37, 20) {
		testing.expect_value(t, SCALES[level], 0.6)
	}
}

@(test)
test_resolution_scaler_reaches_floor_and_recovers :: proc(t: ^testing.T) {
	s := init(0, true)
	levels := drive(&s, 14, 10, 20)
	for level in levels[3:] {
		testing.expect_value(t, level, HALF_LEVEL)
	}
	for level in drive(&s, 0, 5, 20) {
		testing.expect_value(t, level, 0)
	}
}

// It stops at its coarsest allowed level, unless that leaves less than half the frame
// rate.
@(test)
test_resolution_scaler_stops_at_the_coarsest_level :: proc(t: ^testing.T) {
	s := init(60, true)
	s.coarsest = SHARP_LEVEL
	testing.expect_value(t, SCALES[SHARP_LEVEL], 0.7)
	for level in drive(&s, 18, 12, 5) {
		testing.expect_value(t, level, SHARP_LEVEL)
	}
	levels := drive(&s, 0, 70, 5)
	testing.expect_value(t, SCALES[levels[4]], 0.6) // 25 of 30 ms
	levels = drive(&s, 100, 10, 5)
	testing.expect_value(t, levels[4], HALF_LEVEL)
	for level in drive(&s, 0, 5, 5) {
		testing.expect_value(t, level, 0)
	}
}

@(test)
test_resolution_scaler_keeps_full_size_within_budget :: proc(t: ^testing.T) {
	s := init(60, true)
	for level in drive(&s, 0, 10, 20) {
		testing.expect_value(t, level, 0)
	}

	// 30 fps allows twice the cost; disabled never scales.
	slow := init(30, true)
	drive(&slow, 0, 25, 20)
	testing.expect_value(t, slow.level, 0)
	off := init(60, false)
	drive(&off, 0, 100, 20)
	testing.expect_value(t, off.level, 0)
}

// Mostly geometry: a smaller picture saves little, so the size goes back up as
// far as it fits once two sizes have shown that.
@(test)
test_resolution_scaler_tells_fixed_cost_from_pixel_cost :: proc(t: ^testing.T) {
	s := init(30, true) // 30 ms
	for _ in 0 ..< WINDOW {
		record(&s, 60) // the first frames are slow
	}
	testing.expect_value(t, s.level, SHARP_LEVEL)
	levels := drive(&s, 18, 6, 20)
	for level in levels[4:] {
		testing.expect_value(t, level, 0) // all as pixel cost would stop at 92 percent
	}
}

@(test)
test_resolution_scaler_extent :: proc(t: ^testing.T) {
	s := init(60, true)
	s.level = HALF_LEVEL
	width, height := extent(&s, 1920, 1080, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{960, 540})
	width, height = extent(&s, 1920, 1080, true)
	testing.expect_value(t, [2]int{width, height}, [2]int{1920, 1080})
	width, height = extent(&s, 20, 10, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{20, 10})
	s.level = 2 // 85 percent
	width, height = extent(&s, 101, 77, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{86, 66})
}

@(test)
test_resolution_scaler_decides_once_per_window :: proc(t: ^testing.T) {
	s := init(60, true)
	for _ in 0 ..< WINDOW - 1 {
		record(&s, 28)
	}
	testing.expect_value(t, s.level, 0)
	record(&s, 28)
	testing.expect(t, s.level > 0, "a full window")

	// Far over the budget it does not wait for all of them.
	reset(&s)
	for _ in 0 ..< FEWEST - 1 {
		record(&s, 1000)
	}
	testing.expect_value(t, s.level, 0)
	record(&s, 1000)
	testing.expect_value(t, s.level, HALF_LEVEL)
}

// The first movement starts at a size it can keep, and later rests leave alone what
// movement turned out to keep.
@(test)
test_resolution_scaler_guesses_only_until_movement_is_measured :: proc(t: ^testing.T) {
	s := init(60, true)
	estimate(&s, 1000)
	testing.expect_value(t, s.level, HALF_LEVEL)
	for _ in 0 ..< 3 * WINDOW {
		record(&s, 2)
	}
	testing.expect_value(t, s.level, 0)
	estimate(&s, 1000)
	testing.expect_value(t, s.level, 0)
	reset(&s)
	estimate(&s, 1000)
	testing.expect_value(t, s.level, HALF_LEVEL)
}

// A few slow frames do not lower the resolution.
@(test)
test_resolution_scaler_ignores_spikes :: proc(t: ^testing.T) {
	s := init(60, true)
	for i in 0 ..< WINDOW {
		record(&s, 1000 if i < WINDOW / 2 - 1 else 1)
	}
	testing.expect_value(t, s.level, 0)
}

@(test)
test_resolution_budget_is_capped_at_the_highest_frame_rate :: proc(t: ^testing.T) {
	testing.expect_value(t, init(240, true).budget_ms, init(MAX_FPS, true).budget_ms)
	testing.expect_value(t, init(0, true).budget_ms, init(MAX_FPS, true).budget_ms)
	testing.expect_value(t, init(MAX_FPS / 2, true).budget_ms, 2 * init(0, true).budget_ms)
}

@(test)
test_resolution_extent_has_a_floor :: proc(t: ^testing.T) {
	s := init(60, true)
	s.level = HALF_LEVEL
	width, height := extent(&s, 40, 30, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{32, 24})
}

// Another target starts from the size on screen, not from full size.
@(test)
test_resolution_retarget_goes_on_from_the_size_in_use :: proc(t: ^testing.T) {
	s := init(60, true)
	s.level = HALF_LEVEL
	retarget(&s, 120, len(SCALES) - 1)
	testing.expect_value(t, s.level, HALF_LEVEL)

	s.fixed = 0.5
	retarget(&s, 60, len(SCALES) - 1)
	testing.expect_value(t, SCALES[s.level], 0.5)
	s.fixed = 1
	retarget(&s, 60, len(SCALES) - 1)
	testing.expect_value(t, s.level, 0)

	// Not coarser than the new quality goes.
	s.level = len(SCALES) - 1
	retarget(&s, 30, SHARP_LEVEL)
	testing.expect_value(t, s.level, HALF_LEVEL)
}

// A size whose larger neighbour only seems to fit is not left for it over and over.
@(test)
test_resolution_scaler_stops_going_back_and_forth :: proc(t: ^testing.T) {
	s := init(60, true)
	s.coarsest = len(SCALES) - 1
	changes, last := 0, -1
	for _ in 0 ..< 200 {
		for _ in 0 ..< WINDOW {
			// Cheap up to 35 percent, far too slow anywhere above it.
			record(&s, 17 if s.level < len(SCALES) - 1 else 6)
		}
		if last >= 0 && (s.level == len(SCALES) - 1) != (last == len(SCALES) - 1) {
			changes += 1
		}
		last = s.level
	}
	testing.expectf(t, changes < 16, "%d changes of size", changes)
}

// A scale chosen by hand holds whatever frames cost, at rest too.
@(test)
test_resolution_fixed_scale_ignores_cost :: proc(t: ^testing.T) {
	for enabled in ([]bool{true, false}) {
		s := init(60, enabled)
		s.fixed = 0.5
		drive(&s, 100, 10, 5)
		for still in ([]bool{false, true}) {
			width, height := extent(&s, 1920, 1080, still)
			testing.expect_value(t, [2]int{width, height}, [2]int{960, 540})
		}
	}
}
