#+build !linux
package tty

import cterm "core:terminal"

// Fallback without pixel dimensions (cell aspect defaults to 2:1).
query_terminal_size :: proc() -> Size {
	if w, h, ok := cterm.get_terminal_size(); ok {
		return {cols = w, rows = h, ok = true}
	}
	return {}
}
