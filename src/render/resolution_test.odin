package render

import "core:testing"

// Feeds `windows` full decision windows of cost `fixed + per_area * area` and
// returns the level after each.
@(private = "file")
drive :: proc(s: ^Resolution_Scaler, fixed, per_area: f64, windows: int) -> [dynamic]int {
	levels := make([dynamic]int, context.temp_allocator)
	for _ in 0 ..< windows {
		scale := f64(RESOLUTION_SCALES[s.level])
		for _ in 0 ..< RESOLUTION_WINDOW {
			resolution_scaler_record(s, fixed + per_area * scale * scale)
		}
		append(&levels, s.level)
	}
	return levels
}

@(test)
test_resolution_scaler_settles_without_oscillating :: proc(t: ^testing.T) {
	s := resolution_scaler_init(60, true)
	for level in drive(&s, 0, 37, 20) {
		testing.expect_value(t, level, 3)
	}
}

@(test)
test_resolution_scaler_reaches_floor_and_recovers :: proc(t: ^testing.T) {
	s := resolution_scaler_init(0, true)
	levels := drive(&s, 14, 10, 20)
	for level in levels[3:] {
		testing.expect_value(t, level, 4)
	}
	for level in drive(&s, 0, 5, 20) {
		testing.expect_value(t, level, 0)
	}
}

@(test)
test_resolution_scaler_keeps_full_size_within_budget :: proc(t: ^testing.T) {
	s := resolution_scaler_init(60, true)
	for level in drive(&s, 0, 10, 20) {
		testing.expect_value(t, level, 0)
	}

	// 30 fps allows twice the cost; disabled never scales.
	slow := resolution_scaler_init(30, true)
	drive(&slow, 0, 25, 20)
	testing.expect_value(t, slow.level, 0)
	off := resolution_scaler_init(60, false)
	drive(&off, 0, 100, 20)
	testing.expect_value(t, off.level, 0)
}

@(test)
test_resolution_scaler_extent :: proc(t: ^testing.T) {
	s := resolution_scaler_init(60, true)
	s.level = 4
	width, height := resolution_scaler_extent(&s, 1920, 1080, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{960, 540})
	width, height = resolution_scaler_extent(&s, 1920, 1080, true)
	testing.expect_value(t, [2]int{width, height}, [2]int{1920, 1080})
	width, height = resolution_scaler_extent(&s, 20, 10, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{20, 10})
	s.level = 1
	width, height = resolution_scaler_extent(&s, 101, 77, false)
	testing.expect_value(t, [2]int{width, height}, [2]int{86, 66})
}
