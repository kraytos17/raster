package ui

import "core:fmt"
import "core:unicode/utf8"
import "src:logs"

// Messages shown at most, in a window with room and in a small one.
@(private = "file")
LOG_ROWS :: 14

@(private = "file")
LOG_ROWS_SMALL :: 8

// The log needs this much height, at a scale of 1, to show all its rows below the
// panels at the top.
@(private = "file")
LOG_HEIGHT :: 720

// The latest messages along the bottom of the window. Returns the card's height.
draw_log :: proc(canvas: ^Canvas) -> f32 {
	// In letters, which are all as wide.
	SECONDS :: 9
	LEVEL :: 9
	AREA :: 13

	s := canvas.scale
	pad := PAD * s
	letter := text_size(canvas.fonts, .Small, "x")
	title := text_size(canvas.fonts, .Title, "x").y
	row := letter.y + LINE_GAP * s
	limit := LOG_ROWS if canvas.roomy && canvas.height >= LOG_HEIGHT * s else LOG_ROWS_SMALL
	x, w := MARGIN * s, canvas.width - 2 * MARGIN * s
	h := 2 * pad + title + GROUP_GAP * s + f32(limit) * row - LINE_GAP * s
	y := canvas.height - h - MARGIN * s
	card(canvas, x, y, w, h)

	left, right := x + pad, x + w - pad
	letters := int((right - left) / max(letter.x, 1))
	draw_text(canvas.fonts, .Title, left, y + pad, "log", TEXT)
	path := logs.path()
	room := letters - 8
	if runes := utf8.rune_count_in_string(path); runes > room {
		path = fmt.tprintf("…%s", path[utf8.rune_offset(path, runes - room + 1):])
	}

	draw_right(canvas, .Small, right, y + pad + title - letter.y, path, DIM)
	at := y + pad + title + GROUP_GAP * s
	records: [LOG_ROWS]logs.Record
	count := logs.recent(records[:limit])
	if count == 0 {
		draw_text(canvas.fonts, .Small, left, at, "nothing yet", DIM)
	}
	for &record in records[:count] {
		color := DIM
		#partial switch record.level {
		case .Warning:
			color = WARN
		case .Error, .Fatal:
			color = ALARM
		}

		text := string(record.text[:])
		column := left
		draw_text(canvas.fonts, .Small, column, at, fmt.tprintf("%7.1f", record.seconds), DIM)
		column += SECONDS * letter.x
		draw_text(canvas.fonts, .Small, column, at, logs.level_name(record.level), color)
		column += LEVEL * letter.x
		draw_text(canvas.fonts, .Small, column, at, logs.area_name(record.area), DIM)
		column += AREA * letter.x
		cut := shortened(text, max(letters - SECONDS - LEVEL - AREA, 8))
		draw_text(canvas.fonts, .Small, column, at, cut, TEXT)
		at += row
	}
	return h
}
