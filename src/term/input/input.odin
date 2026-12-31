package input

import "core:time"

// Decoded terminal input actions. Wheel actions come from SGR mouse
// reporting (1006); arrows arrive as CSI (`ESC [ A`) or SS3 (`ESC O A`,
// sent in application-cursor mode and by alternate-scroll wheel events).
Key :: enum {
	Forward,
	Back,
	Left,
	Right,
	Rise,
	Fall,
	Wheel_Forward,
	Wheel_Back,
	Toggle_Glyphs,
	Next_Animation,
	Quit,
}

PENDING_CAPACITY :: 128

@(private)
ESCAPE_TIMEOUT :: 50 * time.Millisecond

// Keys that move the camera for as long as they are held.
MOVEMENT :: bit_set[Key]{.Forward, .Back, .Left, .Right, .Rise, .Fall}

// Every key that moves the camera, held or tapped.
MOVES_CAMERA :: MOVEMENT + bit_set[Key]{.Wheel_Forward, .Wheel_Back}

// Kitty keyboard modifiers, in protocol bit order.
Modifier :: enum u16 {
	Shift,
	Alt,
	Ctrl,
	Super,
	Meta,
	Hyper,
	Caps_Lock,
	Num_Lock,
}

Modifiers :: bit_set[Modifier;u16]

// Turns on the kitty keyboard protocol, asking for every key as an escape code
// with press, repeat and release, and for focus changes; then asks whether the
// terminal took it. A terminal without the protocol ignores all of it.
ENABLE_HELD_KEYS :: "\x1b[>11u\x1b[?u\x1b[?1004h"
DISABLE_HELD_KEYS :: "\x1b[?1004l\x1b[<u"

// Incremental parser: sequences may arrive split across reads, so partial
// escape sequences stay pending until completed. A lone ESC only becomes
// Quit after it stays alone for ESCAPE_TIMEOUT, as observed by input_tick.
Parser :: struct {
	pending:   [dynamic; PENDING_CAPACITY]u8,
	esc_since: time.Tick, // first tick that saw the lone ESC, zero = none
	enhanced:  bool, // the terminal reports releases
	held:      bit_set[Key], // movement keys down now; only when enhanced
}

@(private = "file")
arrow_key :: proc(final: u8) -> (Key, bool) {
	switch final {
	case 'A':
		return .Forward, true
	case 'B':
		return .Back, true
	case 'C':
		return .Right, true
	case 'D':
		return .Left, true
	}
	return {}, false
}

// What a kitty keyboard event did.
@(private = "file")
Event :: enum {
	Press,
	Repeat,
	Release,
}

// The key code, modifier bits and event of `code;modifiers:event` parameters,
// each of which may be left out.
@(private = "file")
key_event :: proc(params: []u8) -> (code: int, modifiers: Modifiers, event: Event) {
	fields: [2][2]int // of the first two `;` fields, their first two `:` parts
	field, part: int
	for b in params {
		switch b {
		case ';':
			field, part = field + 1, 0
		case ':':
			part += 1
		case '0' ..= '9':
			if field < 2 && part < 2 {
				fields[field][part] = min(fields[field][part] * 10 + int(b - '0'), 1 << 24)
			}
		}
	}

	event = .Release if fields[1][1] == 3 else .Repeat if fields[1][1] == 2 else .Press
	modifiers_int := max(fields[1][0] - 1, 0)
	for m in Modifier {
		if modifiers_int & (1 << uint(m)) != 0 {
			modifiers += {m}
		}
	}
	return fields[0][0], modifiers, event
}

// Records an event of `key`: movement keys are held from press to release, and
// every key acts once when pressed.
@(private = "file")
apply_event :: proc(parser: ^Parser, key: Key, event: Event, keys: ^[dynamic]Key) {
	if key in MOVEMENT && parser.enhanced {
		if event == .Release {
			parser.held -= {key}
		} else {
			parser.held += {key}
		}
	}
	if event == .Press {
		append(keys, key)
	}
}

@(private = "file")
handle_csi :: proc(parser: ^Parser, params: []u8, final: u8, keys: ^[dynamic]Key) {
	// The answer to the query in ENABLE_HELD_KEYS.
	if len(params) > 0 && params[0] == '?' {
		if final == 'u' {
			parser.enhanced = true
		}
		return
	}
	// Focus lost: releases will go elsewhere.
	if len(params) == 0 && final == 'O' {
		parser.held = {}
		return
	}
	if final == 'u' {
		code, modifiers, event := key_event(params)
		if .Ctrl in modifiers && (code == 'c' || code == 'C') && event == .Press {
			append(keys, Key.Quit)
			return
		}

		key: Key
		ok := true
		switch {
		case code == 27:
			key = .Quit
		case code < 128:
			key, ok = plain_key(u8(code))
		case:
			ok = false
		}
		// A chord is not a key, but its release still lets go.
		if ok && ((.Ctrl not_in modifiers && .Alt not_in modifiers) || event == .Release) {
			apply_event(parser, key, event, keys)
		}
		return
	}
	if len(params) > 0 && params[0] == '<' {
		// SGR mouse: ESC [ < button ; x ; y (M|m). Only wheel is used.
		if final != 'M' {
			return
		}

		button := 0
		index := 1
		for index < len(params) && params[index] >= '0' && params[index] <= '9' {
			button = button * 10 + int(params[index] - '0')
			index += 1
		}
		if button & 64 != 0 {
			switch button & 3 {
			case 0:
				append(keys, Key.Wheel_Forward)
			case 1:
				append(keys, Key.Wheel_Back)
			}
		}
		return
	}
	if key, ok := arrow_key(final); ok {
		_, _, event := key_event(params)
		// A terminal without releases sends every repeat as a press.
		apply_event(parser, key, event, keys)
	}
}

@(private = "file")
plain_key :: proc(b: u8) -> (Key, bool) {
	switch b {
	case 3:
		return .Quit, true
	case 'w', 'W':
		return .Forward, true
	case 's', 'S':
		return .Back, true
	case 'a', 'A':
		return .Left, true
	case 'd', 'D':
		return .Right, true
	case 'e', 'E':
		return .Rise, true
	case 'q', 'Q':
		return .Fall, true
	case 'g', 'G':
		return .Toggle_Glyphs, true
	case '\t':
		return .Next_Animation, true
	}
	return {}, false
}

// Appends bytes read from stdin and decodes every complete sequence.
feed :: proc(parser: ^Parser, bytes: []u8, keys: ^[dynamic]Key) {
	if len(bytes) > 0 {
		parser.esc_since = {}
	}
	append(&parser.pending, ..bytes)

	index := 0
	parse: for index < len(parser.pending) {
		b := parser.pending[index]
		if b != 27 {
			if key, ok := plain_key(b); ok {
				append(keys, key)
			}

			index += 1
			continue
		}
		if index + 1 >= len(parser.pending) {
			break parse // lone ESC at the end: wait for the rest or a tick
		}

		next := parser.pending[index + 1]
		switch next {
		case '[':
			end := index + 2
			for end < len(parser.pending) &&
			    parser.pending[end] >= 0x20 &&
			    parser.pending[end] <= 0x3F {
				end += 1
			}
			// The same limit whether or not the end has arrived, so that keys do
			// not depend on how the reads were split.
			if end - index > 48 {
				index += 1 // runaway sequence: drop the ESC and resync
				continue
			}
			if end >= len(parser.pending) {
				break parse // incomplete CSI: wait for more bytes
			}

			final := parser.pending[end]
			if final < 0x40 || final > 0x7E {
				index += 1 // malformed: drop the ESC and resync
				continue
			}

			handle_csi(parser, parser.pending[index + 2:end], final, keys)
			index = end + 1
			continue
		case 'O':
			if index + 2 >= len(parser.pending) {
				break parse // incomplete SS3: wait
			}
			if key, ok := arrow_key(parser.pending[index + 2]); ok {
				append(keys, key)
			}

			index += 3
			continue
		}
		index += 1 // ESC + other byte (e.g. Alt-key): drop ESC, process next
	}

	// Unconsumed tail (incomplete sequence) stays pending.
	remove_range(&parser.pending, 0, index)
}

// Call once per frame. A lone ESC with no continuation bytes for
// ESCAPE_TIMEOUT is a real Escape key press and becomes Quit.
tick :: proc(parser: ^Parser, keys: ^[dynamic]Key, now: time.Tick) {
	if len(parser.pending) != 1 || parser.pending[0] != 27 {
		parser.esc_since = {}
		return
	}
	if parser.esc_since == {} {
		parser.esc_since = now
	} else if time.tick_diff(parser.esc_since, now) >= ESCAPE_TIMEOUT {
		append(keys, Key.Quit)
		clear(&parser.pending)
		parser.esc_since = {}
	}
}
