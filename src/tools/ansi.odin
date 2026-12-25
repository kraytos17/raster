package main

// Decodes the cell output of the terminal presenter: true-color SGR, absolute
// cursor moves, screen clears and the quadrant, half-block and braille glyphs.
// A cell is drawn 2 * scale pixels wide and 4 * scale tall (1:2 cells).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "src:memory"
import "src:presenter"

MAX_PNG_SCALE :: 64

// Cursor positions are clamped to this many cells per axis, as a terminal
// clamps them to its edge.
@(private)
MAX_SCREEN_AXIS :: 4096

// Largest image ansi_to_png writes.
@(private = "file")
MAX_PNG_PIXELS :: 1 << 26

@(private)
Cell :: struct {
	mask:    u8, // foreground subpixels
	braille: bool, // mask is a 2x4 braille pattern, else a 2x2 quadrant mask
	fg, bg:  u32,
}

@(private)
Screen :: struct {
	cells:      map[[2]int]Cell, // keyed by {column, row}
	cols, rows: int, // extent of everything ever written, clears included
}

// Quadrant glyphs indexed by mask: 1 top-left, 2 top-right, 4 bottom-left,
// 8 bottom-right.
@(private = "file", rodata)
BLOCK_GLYPHS := [16]rune {
	' ',
	'▘',
	'▝',
	'▀',
	'▖',
	'▌',
	'▞',
	'▛',
	'▗',
	'▚',
	'▐',
	'▜',
	'▄',
	'▙',
	'▟',
	'█',
}

@(private)
screen_destroy :: proc(screen: ^Screen) {
	delete(screen.cells)
}

@(private)
parse_ansi :: proc(text: string, allocator := context.allocator) -> (screen: Screen) {
	screen.cells = make(map[[2]int]Cell, allocator)
	fg, bg: u32
	col, row: int
	for i := 0; i < len(text); {
		if text[i] == 0x1b {
			i += 1
			if i >= len(text) || text[i] != '[' {
				continue
			}

			end := i + 1
			for end < len(text) && strings.index_byte("0123456789;?<", text[end]) >= 0 {
				end += 1
			}
			if end >= len(text) {
				break
			}

			params := text[i + 1:end]
			switch text[end] {
			case 'm':
				if color, ok := sgr_color(params, "38;2;"); ok {
					fg = color
				} else if color, ok = sgr_color(params, "48;2;"); ok {
					bg = color
				}
			case 'H':
				row_text, _, col_text := strings.partition(params, ";")
				r, r_ok := strconv.parse_int(row_text, 10)
				c, c_ok := strconv.parse_int(col_text, 10)
				// Positions count from 1, and 0 means 1.
				row = clamp(r, 1, MAX_SCREEN_AXIS) - 1
				col = clamp(c, 1, MAX_SCREEN_AXIS) - 1
				if !r_ok || !c_ok {
					row, col = 0, 0
				}
			case 'J':
				if params == "2" {
					clear(&screen.cells)
				}
			}

			i = end + 1
			continue
		}

		glyph, size := utf8.decode_rune_in_string(text[i:])
		i += size
		cell := Cell {
			fg = fg,
			bg = bg,
		}
		if glyph == '\r' {
			col = 0
			continue
		} else if glyph == '\n' {
			col, row = 0, row + 1
			continue
		} else if glyph >= 0x2800 && glyph <= 0x28FF {
			cell.mask, cell.braille = u8(glyph - 0x2800), true
		} else if mask, found := slice.linear_search(BLOCK_GLYPHS[:], glyph); found {
			cell.mask = u8(mask)
		} else {
			continue
		}

		screen.cells[{col, row}] = cell
		screen.cols = max(screen.cols, col + 1)
		screen.rows = max(screen.rows, row + 1)
		col += 1
	}
	return screen
}

// The color of an SGR parameter string that starts with `prefix`.
@(private = "file")
sgr_color :: proc(params, prefix: string) -> (color: u32, ok: bool) {
	if !strings.has_prefix(params, prefix) {
		return 0, false
	}

	rest := params[len(prefix):]
	for _ in 0 ..< 3 {
		part := strings.split_iterator(&rest, ";") or_return
		value := strconv.parse_uint(part, 10) or_return
		color = color << 8 | u32(value & 0xFF)
	}
	return color, true
}

// Draws the screen into 0x00RRGGBB pixels, row-major and top row first.
@(private)
screen_pixels :: proc(
	screen: Screen,
	scale: int,
	allocator := context.allocator,
) -> (
	pixels: []u32,
	width, height: int,
) {
	// Braille dot bit of each 2x4 position, by row then column.
	braille_bits := [4][2]u8{{0, 3}, {1, 4}, {2, 5}, {6, 7}}
	width, height = screen.cols * 2 * scale, screen.rows * 4 * scale
	pixels = make([]u32, width * height, allocator)
	for at, cell in screen.cells {
		for dot_y in 0 ..< 4 {
			for dot_x in 0 ..< 2 {
				bit := braille_bits[dot_y][dot_x] if cell.braille else u8(dot_y / 2 * 2 + dot_x)
				color := cell.fg if cell.mask >> bit & 1 != 0 else cell.bg
				x := (at.x * 2 + dot_x) * scale
				y := (at.y * 4 + dot_y) * scale
				for line in y ..< y + scale {
					slice.fill(pixels[line * width + x:][:scale], color)
				}
			}
		}
	}
	return pixels, width, height
}

@(private)
ansi_to_png :: proc(input, output: string, scale: int) -> bool {
	data, read_err := os.read_entire_file(input, context.allocator)
	if read_err != nil {
		fmt.eprintfln("tools: could not read %s: %v", input, os.error_string(read_err))
		return false
	}

	defer delete(data)
	screen := parse_ansi(string(data))
	defer screen_destroy(&screen)
	if screen.cols == 0 {
		fmt.eprintfln("tools: no terminal cells in %s", input)
		return false
	}

	area := screen.cols * 2 * scale * screen.rows * 4 * scale
	if area > MAX_PNG_PIXELS {
		fmt.eprintfln(
			"tools: %dx%d cells at scale %d is too large for one image",
			screen.cols,
			screen.rows,
			scale,
		)
		return false
	}

	pixels, width, height := screen_pixels(screen, scale)
	defer delete(pixels)
	frame := memory.Framebuffer {
		width  = width,
		height = height,
		color  = pixels,
	}

	png, ok := presenter.encode_fb_png(&frame, width, height)
	if !ok {
		fmt.eprintfln("tools: could not encode %dx%d PNG", width, height)
		return false
	}

	defer delete(png)
	write_file(output, png[:]) or_return
	fmt.printfln("%s: %dx%d cells -> %dx%dpx", output, screen.cols, screen.rows, width, height)
	return true
}
