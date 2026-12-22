package presenter

import "core:slice"
import "core:testing"
import "core:time"

@(private = "file")
feed_text :: proc(parser: ^Input_Parser, text: string, keys: ^[dynamic]Key) {
	input_feed(parser, transmute([]u8)text, keys)
}

@(private = "file")
expect_keys :: proc(t: ^testing.T, keys: [dynamic]Key, want: []Key, label: string) {
	testing.expect(t, slice.equal(keys[:], want), label)
}

@(test)
test_input_csi_and_ss3_arrows_never_quit :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	// Wheel scrolling in an alternate screen arrives as arrows, in either
	// CSI or SS3 (application cursor) form. Neither may be read as ESC.
	feed_text(&parser, "\x1b[A\x1b[B\x1b[C\x1b[D", &keys)
	expect_keys(t, keys, {.Forward, .Back, .Right, .Left}, "CSI arrows")
	clear(&keys)

	feed_text(&parser, "\x1bOA\x1bOB", &keys)
	expect_keys(t, keys, {.Forward, .Back}, "SS3 arrows")
	testing.expect_value(t, parser.length, 0)
}

@(test)
test_input_split_sequence_waits_for_completion :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b", &keys)
	input_tick(&parser, &keys, time.tick_now())
	testing.expect_value(t, len(keys), 0)
	feed_text(&parser, "[", &keys)
	feed_text(&parser, "A", &keys)
	input_tick(&parser, &keys, time.tick_add(time.tick_now(), time.Second))
	expect_keys(t, keys, {.Forward}, "split CSI completes without Quit")
}

@(test)
test_input_lone_escape_quits_after_timeout :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	start := time.tick_now()
	feed_text(&parser, "\x1b", &keys)
	input_tick(&parser, &keys, start)
	input_tick(&parser, &keys, time.tick_add(start, ESCAPE_TIMEOUT / 2))
	testing.expect_value(t, len(keys), 0)
	input_tick(&parser, &keys, time.tick_add(start, ESCAPE_TIMEOUT))
	expect_keys(t, keys, {.Quit}, "lone ESC quits")
	testing.expect_value(t, parser.length, 0)
}

@(test)
test_input_sgr_mouse_wheel_and_ignored_events :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b[<64;10;5M\x1b[<65;10;5M", &keys)
	expect_keys(t, keys, {.Wheel_Forward, .Wheel_Back}, "wheel up/down")
	clear(&keys)

	// Click, release, motion, and horizontal wheel tilt are ignored.
	feed_text(&parser, "\x1b[<0;5;5M\x1b[<0;5;5m\x1b[<35;5;5M\x1b[<66;5;5M", &keys)
	testing.expect_value(t, len(keys), 0)
}

@(test)
test_input_modified_unknown_and_plain_keys :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b[1;5C\x1b[2~\x1b[I", &keys)
	expect_keys(t, keys, {.Right}, "modified arrow kept, unknown CSI ignored")
	clear(&keys)

	feed_text(&parser, "wasdeq\x03", &keys)
	expect_keys(t, keys, {.Forward, .Left, .Back, .Right, .Rise, .Fall, .Quit}, "plain keys")
	clear(&keys)

	feed_text(&parser, "g", &keys)
	expect_keys(t, keys, {.Toggle_Glyphs}, "glyph toggle key")
}

@(test)
test_input_malformed_and_runaway_sequences_resync :: proc(t: ^testing.T) {
	parser: Input_Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b[\x01w", &keys)
	expect_keys(t, keys, {.Forward}, "malformed CSI drops ESC and resyncs")
	clear(&keys)

	runaway := "\x1b[111111111111111111111111111111111111111111111111111111111111"
	feed_text(&parser, runaway, &keys)
	testing.expect_value(t, len(keys), 0)
	testing.expect_value(t, parser.length, 0)
}
