package input

import "core:slice"
import "core:testing"
import "core:time"

@(private = "file")
feed_text :: proc(parser: ^Parser, text: string, keys: ^[dynamic]Key) {
	feed(parser, transmute([]u8)text, keys)
}

@(private = "file")
expect_keys :: proc(t: ^testing.T, keys: [dynamic]Key, want: []Key, label: string) {
	testing.expectf(t, slice.equal(keys[:], want), "%s: got %v, want %v", label, keys[:], want)
}

@(test)
test_input_csi_and_ss3_arrows_never_quit :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	// Wheel scrolling in an alternate screen arrives as arrows, in either
	// CSI or SS3 (application cursor) form. Neither may be read as ESC.
	feed_text(&parser, "\x1b[A\x1b[B\x1b[C\x1b[D", &keys)
	expect_keys(t, keys, {.Forward, .Back, .Right, .Left}, "CSI arrows")
	clear(&keys)

	feed_text(&parser, "\x1bOA\x1bOB", &keys)
	expect_keys(t, keys, {.Forward, .Back}, "SS3 arrows")
	testing.expect_value(t, len(parser.pending), 0)
}

// With the kitty keyboard protocol a movement key is down from its press to its
// release, acts once when pressed, and is let go when focus leaves.
@(test)
test_input_holds_movement_keys_until_released :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b[?11u", &keys)
	testing.expect(t, parser.enhanced, "the reply turns releases on")

	Case :: struct {
		bytes: string,
		held:  bit_set[Key],
		keys:  []Key,
	}
	cases := []Case {
		{"\x1b[119u", {.Forward}, {.Forward}},
		{"\x1b[119;1:2u", {.Forward}, {}},
		{"\x1b[1;1:1C", {.Forward, .Right}, {.Right}},
		// Shift held changes nothing; arrows may come without parameters.
		{"\x1b[101;2u\x1b[B", {.Forward, .Right, .Rise, .Back}, {.Rise, .Back}},
		// A release counts whatever else is held by then.
		{"\x1b[119;5:3u\x1b[1;1:3C", {.Rise, .Back}, {}},
		{"\x1b[101;1:3u\x1b[1;1:3B", {}, {}},
		// Chords and other keys do nothing.
		{"\x1b[100;5u\x1b[57441;2u", {}, {}},
		{"\x1b[103u\x1b[103;1:2u\x1b[103;1:3u\x1b[9u", {}, {.Toggle_Glyphs, .Next_Animation}},
		{"\x1b[97u", {.Left}, {.Left}},
		{"\x1b[O\x1b[I", {}, {}},
		{"\x1b[99;5u\x1b[27u", {}, {.Quit, .Quit}},
	}
	for c in cases {
		clear(&keys)
		feed_text(&parser, c.bytes, &keys)
		testing.expectf(t, parser.held == c.held, "%q: held %v", c.bytes, parser.held)
		expect_keys(t, keys, c.keys, c.bytes)
	}
}

// A terminal that does not report releases must never leave a key held.
@(test)
test_input_holds_nothing_without_release_reports :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "w\x1b[A\x1b[1;5C", &keys)
	testing.expect_value(t, parser.held, bit_set[Key]{})
	expect_keys(t, keys, {.Forward, .Forward, .Right}, "legacy keys")
}

@(test)
test_input_split_sequence_waits_for_completion :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b", &keys)
	tick(&parser, &keys, time.tick_now())
	testing.expect_value(t, len(keys), 0)
	feed_text(&parser, "[", &keys)
	feed_text(&parser, "A", &keys)
	tick(&parser, &keys, time.tick_add(time.tick_now(), time.Second))
	expect_keys(t, keys, {.Forward}, "split CSI completes without Quit")
}

@(test)
test_input_lone_escape_quits_after_timeout :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	start := time.tick_now()
	feed_text(&parser, "\x1b", &keys)
	tick(&parser, &keys, start)
	tick(&parser, &keys, time.tick_add(start, ESCAPE_TIMEOUT / 2))
	testing.expect_value(t, len(keys), 0)
	tick(&parser, &keys, time.tick_add(start, ESCAPE_TIMEOUT))
	expect_keys(t, keys, {.Quit}, "lone ESC quits")
	testing.expect_value(t, len(parser.pending), 0)
}

@(test)
test_input_sgr_mouse_wheel_and_ignored_events :: proc(t: ^testing.T) {
	parser: Parser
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
	parser: Parser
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
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "\x1b[\x01w", &keys)
	expect_keys(t, keys, {.Forward}, "malformed CSI drops ESC and resyncs")
	clear(&keys)

	runaway := "\x1b[111111111111111111111111111111111111111111111111111111111111"
	feed_text(&parser, runaway, &keys)
	testing.expect_value(t, len(keys), 0)
	testing.expect_value(t, len(parser.pending), 0)
	feed_text(&parser, "w", &keys)
	expect_keys(t, keys, {.Forward}, "keys decode again after a runaway")
}

// A read can end anywhere inside a sequence; the next one completes it.
@(test)
test_input_sequences_decode_however_reads_split_them :: proc(t: ^testing.T) {
	Case :: struct {
		text: string,
		want: []Key,
	}
	cases := []Case {
		{"\x1b[A", {.Forward}},
		{"\x1bOD", {.Left}},
		{"\x1b[<65;120;40M", {.Wheel_Back}},
		{"\x1b[1;5B", {.Back}},
	}
	for c in cases {
		for split in 1 ..< len(c.text) {
			parser: Parser
			keys := make([dynamic]Key)
			defer delete(keys)

			start := time.tick_now()
			feed_text(&parser, c.text[:split], &keys)
			testing.expectf(t, len(keys) == 0, "%q: early key at %d", c.text, split)
			// Only a lone ESC may time out; a longer prefix keeps waiting.
			if split > 1 {
				tick(&parser, &keys, start)
				tick(&parser, &keys, time.tick_add(start, time.Second))
			}
			feed_text(&parser, c.text[split:], &keys)
			testing.expectf(
				t,
				slice.equal(keys[:], c.want),
				"%q split at %d: %v",
				c.text,
				split,
				keys[:],
			)
			testing.expect_value(t, len(parser.pending), 0)
		}
	}
}

@(test)
test_input_escape_followed_by_a_key_is_that_key :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	// Alt-w arrives as ESC w.
	feed_text(&parser, "\x1bw", &keys)
	tick(&parser, &keys, time.tick_now())
	expect_keys(t, keys, {.Forward}, "Alt-key")
	testing.expect_value(t, len(parser.pending), 0)
}

@(test)
test_input_escape_timeout_restarts_after_new_bytes :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	start := time.tick_now()
	feed_text(&parser, "\x1b", &keys)
	tick(&parser, &keys, start)
	feed_text(&parser, "[A\x1b", &keys)
	clear(&keys)

	// The second ESC is new: the first one's age does not count.
	later := time.tick_add(start, time.Second)
	tick(&parser, &keys, later)
	testing.expect_value(t, len(keys), 0)
	tick(&parser, &keys, time.tick_add(later, ESCAPE_TIMEOUT))
	expect_keys(t, keys, {.Quit}, "second ESC")
}

@(test)
test_input_upper_case_tab_and_modified_wheel :: proc(t: ^testing.T) {
	parser: Parser
	keys := make([dynamic]Key)
	defer delete(keys)

	feed_text(&parser, "WASDEQG\t", &keys)
	expect_keys(
		t,
		keys,
		{.Forward, .Left, .Back, .Right, .Rise, .Fall, .Toggle_Glyphs, .Next_Animation},
		"caps lock and tab",
	)
	clear(&keys)

	// Modifier bits add to the wheel's button number.
	feed_text(&parser, "\x1b[<68;1;1M\x1b[<81;1;1M", &keys)
	expect_keys(t, keys, {.Wheel_Forward, .Wheel_Back}, "shift and control wheel")
}

@(test)
test_overlong_sequences_decode_the_same_however_split :: proc(t: ^testing.T) {
	text :=
		"\x1b[<" + "3333333333" + "3333333333" + "3333333333" + "3333333333" + "3333333333" + "gu"
	decode :: proc(text: string, split: int) -> (count: int) {
		parser: Parser
		keys: [dynamic]Key
		defer delete(keys)
		feed(&parser, transmute([]u8)text[:split], &keys)
		feed(&parser, transmute([]u8)text[split:], &keys)
		return len(keys)
	}
	whole := decode(text, len(text))
	for split in 0 ..< len(text) {
		testing.expect_value(t, decode(text, split), whole)
	}
}
