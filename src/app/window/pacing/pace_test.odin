package pacing

import "core:testing"

// Every picture stays up for the same whole number of refreshes, never more often
// than asked for.
@(test)
test_pictures_are_paced_to_whole_refreshes :: proc(t: ^testing.T) {
	Case :: struct {
		refresh: f32,
		fps:     int,
		shown:   f64, // pictures a second
	}
	for c in ([]Case {
			{90, 60, 45},
			{90, 120, 90},
			{90, 30, 30},
			{60, 60, 60},
			{59.94, 60, 59.94},
			{144, 60, 48},
			{0, 60, 60}, // the display does not say
		}) {
		interval := pace_ns(c.refresh, c.fps)
		testing.expectf(t, abs(1e9 / f64(interval) - c.shown) < 0.01, "%v: %d ns", c, interval)
	}
	testing.expect_value(t, pace_ns(90, 0), 0)
}
