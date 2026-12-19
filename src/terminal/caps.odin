package presenter

import "core:strings"

// Image display protocols a terminal may support. Unicode is the universal
// glyph fallback (presenter.odin).
Term_Protocol :: enum {
	Unicode,
	Kitty,
	ITerm2,
	Sixel,
}

// Maps an override string (CLI flag or env value) to a protocol.
// Unknown and "auto" values return forced=false (fall through to detection).
term_protocol_from_override :: proc(value: string) -> (protocol: Term_Protocol, forced: bool) {
	switch value {
	case "kitty":
		return .Kitty, true
	case "iterm2":
		return .ITerm2, true
	case "sixel":
		return .Sixel, true
	case "unicode":
		return .Unicode, true
	}
	return .Unicode, false
}

// Resolves the terminal image protocol from environment variables.
// `lookup` abstracts os.lookup_env for testability. Resolution order:
// RASTER_TERM_PROTOCOL override > TERM_PROGRAM > TERM > Unicode.
// `forced` is true when the override selected a concrete protocol.
term_protocol_from_env :: proc(
	lookup: proc(name: string) -> (string, bool),
) -> (
	protocol: Term_Protocol,
	forced: bool,
) {
	if value, ok := lookup("RASTER_TERM_PROTOCOL"); ok {
		if _, _ = term_protocol_from_override(value); forced {
			return protocol, true
		}
	}
	if program, ok := lookup("TERM_PROGRAM"); ok {
		switch program {
		case "iTerm.app", "vscode":
			return .ITerm2, false
		case "WezTerm", "ghostty", "kitty", "Contour", "Rio":
			return .Kitty, false
		}
	}
	if term, ok := lookup("TERM"); ok {
		if strings.contains(term, "kitty") ||
		   strings.contains(term, "ghostty") ||
		   strings.contains(term, "wezterm") {
			return .Kitty, false
		}
		if strings.contains(term, "iterm") {
			return .ITerm2, false
		}
		if strings.contains(term, "sixel") || strings.contains(term, "mlterm") {
			return .Sixel, false
		}
	}
	return .Unicode, false
}

// Synchronized-output mode (DECSET 2026) support by env heuristics:
// terminals known to honor it so frame writes appear atomically.
term_sync_supported :: proc(lookup: proc(name: string) -> (string, bool)) -> bool {
	if program, ok := lookup("TERM_PROGRAM"); ok {
		switch program {
		case "WezTerm", "ghostty", "kitty", "iTerm.app":
			return true
		}
	}
	if term, ok := lookup("TERM"); ok {
		if strings.contains(term, "kitty") ||
		   strings.contains(term, "ghostty") ||
		   strings.contains(term, "wezterm") {
			return true
		}
	}
	return false
}

// Wraps the builder segment appended since `start` in a tmux passthrough
// sequence: ESC P tmux; <segment with every ESC doubled> ESC \.
tmux_wrap :: proc(builder: ^strings.Builder, start: int) {
	full := strings.to_string(builder^)
	prefix_str := strings.clone(full[:start], context.temp_allocator)
	segment := strings.clone(full[start:], context.temp_allocator)
	wrapped := make([dynamic]byte, 0, len(segment) * 2 + 16, context.temp_allocator)

	defer delete(wrapped)
	apc_prefix := "\x1bPtmux;"
	append(&wrapped, ..transmute([]byte)apc_prefix)
	for byte in transmute([]byte)segment {
		if byte == 0x1B {
			append(&wrapped, 0x1B)
		}
		append(&wrapped, byte)
	}

	suffix := "\x1b\\"
	append(&wrapped, ..transmute([]byte)suffix)
	strings.builder_reset(builder)
	strings.write_string(builder, prefix_str)
	strings.write_bytes(builder, wrapped[:])
}
