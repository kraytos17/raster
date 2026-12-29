package caps

import "core:slice"
import "core:strings"

// Image display protocols a terminal may support. Unicode is the universal
// glyph fallback (term/cells).
Env_Lookup :: #type proc(name: string) -> (string, bool)

Protocol :: enum {
	Unicode,
	Kitty,
	ITerm2,
	Sixel,
}

@(rodata)
PROTOCOL_NAMES := [Protocol]string{.Unicode = "unicode", .Kitty = "kitty", .ITerm2 = "iterm2", .Sixel = "sixel"}

// Maps an override string (CLI flag or env value) to a protocol.
// Unknown and "auto" values return forced=false (fall through to detection).
from_override :: proc(value: string) -> (protocol: Protocol, forced: bool) {
	index, found := slice.linear_search(slice.enumerated_array(&PROTOCOL_NAMES), value)
	return Protocol(index), found
}

Terminal :: struct {
	protocol:    Protocol,
	forced:      bool,
	sync_output: bool,
	tmux:        bool,
}

// One detection result: the protocol (an explicit override wins over the
// environment), synchronized-output support and tmux presence.
detect :: proc(override: Maybe(Protocol), lookup: Env_Lookup) -> Terminal {
	protocol, forced := from_env(lookup)
	if chosen, ok := override.?; ok {
		protocol, forced = chosen, true
	}
	_, tmux := lookup("TMUX")
	return {protocol = protocol, forced = forced, sync_output = sync_supported(lookup), tmux = tmux}
}

@(private = "file")
is_modern_term :: proc(term: string) -> bool {
	return strings.contains(term, "kitty") || strings.contains(term, "ghostty") || strings.contains(term, "wezterm")
}

// Resolves the terminal image protocol from environment variables.
// `lookup` abstracts os.lookup_env for testability. Resolution order:
// RASTER_TERM_PROTOCOL override > TERM_PROGRAM > TERM > Unicode.
// `forced` is true when the override selected a concrete protocol.
from_env :: proc(
	lookup: proc(name: string) -> (string, bool),
) -> (
	protocol: Protocol,
	forced: bool,
) {
	if value, ok := lookup("RASTER_TERM_PROTOCOL"); ok {
		if p2, f2 := from_override(value); f2 {
			return p2, true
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
		if is_modern_term(term) {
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
sync_supported :: proc(lookup: proc(name: string) -> (string, bool)) -> bool {
	if program, ok := lookup("TERM_PROGRAM"); ok {
		switch program {
		case "WezTerm", "ghostty", "kitty", "iTerm.app":
			return true
		}
	}
	if term, ok := lookup("TERM"); ok && is_modern_term(term) {
		return true
	}
	return false
}
