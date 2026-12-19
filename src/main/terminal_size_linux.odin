#+build linux
package main

import "core:sys/linux"

// Queries rows/cols plus the window's pixel size (when the terminal
// reports it) so the presenter can derive the true cell aspect ratio.
query_terminal_size :: proc() -> Terminal_Size {
	Winsize :: struct {
		row, col, xpixel, ypixel: u16,
	}

	ws: Winsize
	if linux.ioctl(linux.Fd(1), linux.TIOCGWINSZ, uintptr(&ws)) == 0 && ws.col > 0 && ws.row > 0 {
		return {
			cols = int(ws.col),
			rows = int(ws.row),
			xpixel = int(ws.xpixel),
			ypixel = int(ws.ypixel),
			ok = true,
		}
	}
	return {}
}
