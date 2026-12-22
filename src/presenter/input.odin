package presenter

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

INPUT_PENDING_CAPACITY :: 128

@(private)
ESCAPE_TIMEOUT :: 50 * time.Millisecond

// Incremental parser: sequences may arrive split across reads, so partial
// escape sequences stay pending until completed. A lone ESC only becomes
// Quit after it stays alone for ESCAPE_TIMEOUT, as observed by input_tick.
Input_Parser :: struct {
	pending:   [INPUT_PENDING_CAPACITY]u8,
	length:    int,
	esc_since: time.Tick, // first tick that saw the lone ESC, zero = none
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

@(private = "file")
handle_csi :: proc(params: []u8, final: u8, keys: ^[dynamic]Key) {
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
		append(keys, key)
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
input_feed :: proc(parser: ^Input_Parser, bytes: []u8, keys: ^[dynamic]Key) {
	if len(bytes) > 0 {
		parser.esc_since = {}
	}
	for b in bytes {
		if parser.length >= INPUT_PENDING_CAPACITY {
			break
		}

		parser.pending[parser.length] = b
		parser.length += 1
	}

	index := 0
	parse: for index < parser.length {
		b := parser.pending[index]
		if b != 27 {
			if key, ok := plain_key(b); ok {
				append(keys, key)
			}

			index += 1
			continue
		}
		if index + 1 >= parser.length {
			break parse // lone ESC at the end: wait for the rest or a tick
		}

		next := parser.pending[index + 1]
		switch next {
		case '[':
			end := index + 2
			for end < parser.length && parser.pending[end] >= 0x20 && parser.pending[end] <= 0x3F {
				end += 1
			}
			if end >= parser.length {
				if end - index > 48 {
					index += 1 // runaway sequence: drop the ESC and resync
					continue
				}
				break parse // incomplete CSI: wait for more bytes
			}

			final := parser.pending[end]
			if final < 0x40 || final > 0x7E {
				index += 1 // malformed: drop the ESC and resync
				continue
			}

			handle_csi(parser.pending[index + 2:end], final, keys)
			index = end + 1
			continue
		case 'O':
			if index + 2 >= parser.length {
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
	remaining := parser.length - index
	for i in 0 ..< remaining {
		parser.pending[i] = parser.pending[index + i]
	}
	parser.length = remaining
}

// Call once per frame. A lone ESC with no continuation bytes for
// ESCAPE_TIMEOUT is a real Escape key press and becomes Quit.
input_tick :: proc(parser: ^Input_Parser, keys: ^[dynamic]Key, now: time.Tick) {
	if parser.length != 1 || parser.pending[0] != 27 {
		parser.esc_since = {}
		return
	}
	if parser.esc_since == {} {
		parser.esc_since = now
	} else if time.tick_diff(parser.esc_since, now) >= ESCAPE_TIMEOUT {
		append(keys, Key.Quit)
		parser.length = 0
		parser.esc_since = {}
	}
}
