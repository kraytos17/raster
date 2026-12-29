package ui

// The window's own widgets: cards of text, the help, the log and the lists, drawn with
// SDL at a display scale. Nothing here knows what the window shows.

import "core:fmt"
import "core:unicode/utf8"
import "vendor:sdl3"

MARGIN :: 14

PAD :: 14

RADIUS :: 8

LINE_GAP :: 4

// Between groups of lines in a panel.
GROUP_GAP :: 10

// Longer names are cut, so that the panels at the top cannot meet.
@(private = "file")
NAME_RUNES :: 28

TEXT :: Color{236, 238, 244, 255}

DIM :: Color{160, 168, 186, 255}

ACCENT :: Color{110, 231, 210, 255}

WARN :: Color{255, 205, 110, 255}

ALARM :: Color{255, 122, 122, 255}

PANEL :: Color{13, 15, 21, 226}

KEYCAP :: Color{52, 58, 72, 255}

RULE :: Color{255, 255, 255, 28}

Line :: struct {
	text:  string,
	role:  Role,
	color: Color,
}

Canvas :: struct {
	renderer:      ^sdl3.Renderer,
	fonts:         ^Fonts,
	scale:         f32,
	width, height: f32,
	roomy:         bool,
}

card :: proc(canvas: ^Canvas, x, y, w, h: f32) {
	rounded_rect(canvas.renderer, x, y, w, h, RADIUS * canvas.scale, PANEL)
}

lines_size :: proc(canvas: ^Canvas, lines: []Line) -> (size: [2]f32) {
	for line, i in lines {
		extent := text_size(canvas.fonts, line.role, line.text)
		size.x = max(size.x, extent.x)
		size.y += extent.y + (LINE_GAP * canvas.scale if i > 0 else 0)
	}
	return size + 2 * PAD * canvas.scale
}

// A card of lines with its top left corner at x, y.
panel :: proc(canvas: ^Canvas, x, y: f32, lines: []Line) {
	size := lines_size(canvas, lines)
	card(canvas, x, y, size.x, size.y)
	line_y := y + PAD * canvas.scale
	for line in lines {
		draw_text(canvas.fonts, line.role, x + PAD * canvas.scale, line_y, line.text, line.color)
		line_y += text_size(canvas.fonts, line.role, line.text).y + LINE_GAP * canvas.scale
	}
}

draw_right :: proc(canvas: ^Canvas, role: Role, right, y: f32, text: string, color: Color) {
	draw_text(canvas.fonts, role, right - text_size(canvas.fonts, role, text).x, y, text, color)
}

shortened :: proc(name: string, runes := NAME_RUNES) -> string {
	if utf8.rune_count_in_string(name) <= runes {
		return name
	}
	return fmt.tprintf("%s…", name[:utf8.rune_offset(name, runes - 1)])
}
