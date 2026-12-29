package pacing

// What the frame rate did, told once a second while the picture moves, and why it
// dropped: a frame that took much longer, a size that cannot get smaller, heat.

import "core:fmt"
import "core:slice"
import "src:app/machine"
import "src:logs"

@(private = "file")
SECOND_NS :: 1_000_000_000

// Fewer moving frames than this in a second say nothing about the frame rate.
@(private = "file")
FEWEST_FRAMES :: 10

// A frame has to take this long to be worth telling, and so many times the usual.
@(private = "file")
HITCH_MS :: 50

@(private = "file")
HITCH_FACTOR :: 2.5

// Reports in a row below the frame rate aimed for.
@(private = "file")
SLOW_REPORTS :: 3

// Below this share of the frame rate aimed for, it is missed.
@(private = "file")
SLOW_SHARE :: 0.85

// Slowed by heat for so much of a second.
@(private = "file")
HOT_MS :: 200

Pulse :: struct {
	frames:             [dynamic; 512]f32, // ms of each moving frame since the last report
	stages:             [Stage]f32, // their sum
	since_ns, hitch_ns: u64,
	hitches_skipped:    int,
	slow_reports:       int,
	told_slow:          bool, // for this model and quality
	told_hot:           bool,
	throttled_ms:       Maybe(int), // at the last report, nil if the one before had no frames
}

// Starts over, for another model or quality.
pulse_reset :: proc(pulse: ^Pulse) {
	clear(&pulse.frames)
	pulse.stages = {}
	pulse.slow_reports, pulse.told_slow = 0, false
}

// Counts a moving frame that came `ms` after the one before, at `now_ns`.
pulse_frame :: proc(stats: ^Stats, ms: f32, now_ns: u64) {
	pulse := &stats.pulse
	if len(pulse.frames) == cap(pulse.frames) {
		return
	}
	if len(pulse.frames) >= 8 && ms > HITCH_MS {
		usual := median(pulse.frames)
		if ms > HITCH_FACTOR * usual {
			report_hitch(stats, ms, usual, now_ns)
		}
	}

	append(&pulse.frames, ms)
	for stage_ms, stage in stats.last {
		pulse.stages[stage] += stage_ms
	}
}

// The middle one of a copy of the times.
@(private = "file")
median :: proc(frames: [dynamic; 512]f32) -> f32 {
	sorted := frames
	slice.sort(sorted[:])
	return sorted[len(sorted) / 2]
}

// The stage that took longest, of those not left out.
@(private = "file")
longest_stage :: proc(times: [Stage]f32, skip: bit_set[Stage] = {}) -> (longest: Stage) {
	best: f32 = -1
	for ms, stage in times {
		if stage not_in skip && ms > best {
			longest, best = stage, ms
		}
	}
	return
}

@(private = "file")
report_hitch :: proc(stats: ^Stats, ms, usual: f32, now: u64) {
	pulse := &stats.pulse
	if pulse.hitch_ns != 0 && now - pulse.hitch_ns < SECOND_NS {
		pulse.hitches_skipped += 1
		return
	}

	longest := longest_stage(stats.last)
	second := longest_stage(stats.last, {longest})
	more := ""
	if pulse.hitches_skipped > 0 {
		more = fmt.tprintf(" (%d more since the last)", pulse.hitches_skipped)
	}
	logs.debug(
		.Render,
		"one frame took %.0f ms against %.1f ms usually: %s %.0f ms, %s %.0f ms%s",
		ms,
		usual,
		STAGE_NAMES[longest],
		stats.last[longest],
		STAGE_NAMES[second],
		stats.last[second],
		more,
	)
	pulse.hitch_ns, pulse.hitches_skipped = now, 0
}

// What a report says of the run besides its frames.
Report :: struct {
	now_ns:      u64,
	size:        [2]int, // of the picture
	full_height: int, // of the window
	quality:     string,
	target_fps:  int, // 0 for no limit
	at_smallest: bool, // the render size cannot get smaller
	model:       string,
}

// Tells about the last second, if it is over. Call it once a round.
pulse_report :: proc(stats: ^Stats, report: Report) {
	pulse := &stats.pulse
	if pulse.since_ns == 0 {
		pulse.since_ns, pulse.throttled_ms = report.now_ns, nil
		return
	}
	if report.now_ns - pulse.since_ns < SECOND_NS {
		return
	}

	frames := pulse.frames
	stages := pulse.stages
	pulse.since_ns, pulse.stages = report.now_ns, {}
	clear(&pulse.frames)
	if len(frames) < FEWEST_FRAMES ||
	   !logs.wanted(.Debug, .Render) && !logs.wanted(.Warning, .Machine) {
		pulse.throttled_ms = nil
		return
	}

	// The time the heat took is only known from one report to the next.
	reading := machine.read()
	hot_ms := -1
	if before, was := pulse.throttled_ms.?; was {
		if now, is := reading.throttled_ms.?; is {
			hot_ms = now - before
		}
	}

	pulse.throttled_ms = reading.throttled_ms
	total, slowest: f32
	for ms in frames {
		total += ms
		slowest = max(slowest, ms)
	}

	fps := 1000 * f32(len(frames)) / total
	count := f32(len(frames))
	logs.debug(
		.Render,
		"%.0f fps over %.1f s: median %.1f ms, slowest %.1f ms, %dx%d (%.0f%%), %s; backdrop %.1f, shadows %.1f, surfaces %.1f, glass %.1f, finish %.1f, upload %.1f ms%s",
		fps,
		total / 1000,
		median(frames),
		slowest,
		report.size.x,
		report.size.y,
		100 * f32(report.size.y) / f32(max(report.full_height, 1)),
		report.quality,
		stages[.Backdrop] / count,
		stages[.Shadows] / count,
		stages[.Surfaces] / count,
		stages[.Glass] / count,
		stages[.Finish] / count,
		stages[.Upload] / count,
		describe(reading, hot_ms),
	)

	target := report.target_fps
	behind := fps < SLOW_SHARE * f32(target)
	report_slow(pulse, report, fps, stages, behind)
	if behind && hot_ms >= HOT_MS && !pulse.told_hot {
		pulse.told_hot = true
		if celsius, known := reading.celsius.?; known {
			logs.warn(
				.Machine,
				"the CPU was slowed by heat for %d ms of the last second, at %d °C: %.0f fps instead of %d; better cooling helps, or another quality (M)",
				hot_ms,
				celsius,
				fps,
				target,
			)
		} else {
			logs.warn(
				.Machine,
				"the CPU was slowed by heat for %d ms of the last second: %.0f fps instead of %d; better cooling helps, or another quality (M)",
				hot_ms,
				fps,
				target,
			)
		}
	}
}

// What is known of `reading`, as the end of a line.
@(private = "file")
describe :: proc(reading: machine.Reading, hot_ms: int) -> string {
	if reading.mhz == nil && reading.celsius == nil {
		return ""
	}

	text := "; CPU"
	if mhz, ok := reading.mhz.?; ok {
		text = fmt.tprintf("%s %d MHz", text, mhz)
	}
	if celsius, ok := reading.celsius.?; ok {
		text = fmt.tprintf("%s %d °C", text, celsius)
	}
	if hot_ms >= 0 {
		text = fmt.tprintf("%s, slowed by heat for %d ms", text, hot_ms)
	}
	return text
}

// Says once if the smallest size does not reach the frame rate either.
@(private = "file")
report_slow :: proc(pulse: ^Pulse, report: Report, fps: f32, stages: [Stage]f32, behind: bool) {
	if !behind || !report.at_smallest {
		pulse.slow_reports = 0
		return
	}

	pulse.slow_reports += 1
	if pulse.told_slow || pulse.slow_reports < SLOW_REPORTS {
		return
	}

	pulse.told_slow = true
	total: f32
	for ms in stages {
		total += ms
	}

	longest := longest_stage(stages)
	logs.info(
		.Render,
		"%s cannot hold %d fps: %.0f fps at %dx%d, the smallest size this quality allows; %.0f%% of a frame goes to: %s",
		report.model,
		report.target_fps,
		fps,
		report.size.x,
		report.size.y,
		100 * stages[longest] / max(total, 0.01),
		STAGE_NAMES[longest],
	)
}
