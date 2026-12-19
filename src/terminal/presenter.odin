package presenter

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "src:memory"

// Stateful terminal presenter state: previous frame's packed subpixel
// colors (top,bottom per cell, sentinel-tagged so zero-init never matches)
// for diff emission. Resize reallocates and zeroes, forcing a full redraw.
Presenter :: struct {
	prev:      []u32,
	cols:      int,
	rows:      int,
	allocator: runtime.Allocator,
}

presenter_init :: proc(allocator := context.allocator) -> Presenter {
	return {allocator = allocator}
}

presenter_destroy :: proc(p: ^Presenter) {
	if p.prev != nil {
		delete(p.prev, p.allocator)
		p.prev = nil
	}
	p.cols = 0
	p.rows = 0
}

// Forces the next encode to redraw every cell (used after external clears).
presenter_reset :: proc(p: ^Presenter) {
	p.cols = 0
	p.rows = 0
	if p.prev != nil {
		slice.fill(p.prev, u32(0))
	}
}

@(private = "file")
pack_rgb_sentinel :: proc(color: u32) -> u32 {
	return 0x100_0000 | (color & 0x00FF_FFFF)
}

// Encodes one framebuffer into true-color ANSI half-block cells appended to
// `builder`. The framebuffer is fitted into the cell grid preserving aspect
// (half-block pixels are square on standard 1:2 cells), letterboxed with
// the framebuffer corner color, and downscaled by exact box averaging.
// Only cells whose top/bottom colors changed since the previous encode are
// emitted (with explicit cursor moves); an unchanged frame appends nothing.
encode_frame :: proc(
	p: ^Presenter,
	fb: ^memory.Framebuffer,
	cols, rows: int,
	builder: ^strings.Builder,
) {
	if fb.width < 1 || fb.height < 1 || len(fb.color) == 0 {
		return
	}
	ncols := max(cols, 1)
	nrows := max(rows, 1)

	needed := ncols * nrows * 2
	if ncols != p.cols || nrows != p.rows {
		if len(p.prev) < needed {
			if p.prev != nil {
				delete(p.prev, p.allocator)
			}
			p.prev = make([]u32, needed, p.allocator)
		}
		slice.fill(p.prev[:needed], u32(0))
		p.cols = ncols
		p.rows = nrows
	}

	px_rows := nrows * 2
	scale := min(f32(ncols) / f32(fb.width), f32(px_rows) / f32(fb.height))
	used_w := max(1, int(f32(fb.width) * scale))
	used_h := max(1, int(f32(fb.height) * scale))
	origin_x := (ncols - used_w) / 2
	origin_y := (px_rows - used_h) / 2

	corner := fb.color[0]
	bar_rgb := corner & 0x00FF_FFFF

	cur_x, cur_y := -1, -1
	last_fg: u32 = 0
	last_bg: u32 = 0

	sample_box :: proc(fb: ^memory.Framebuffer, sx0, sy0, sx1, sy1: int) -> (r, g, b: u32) {
		sum_r: u32 = 0
		sum_g: u32 = 0
		sum_b: u32 = 0
		count: u32 = 0
		for sy in sy0 ..< sy1 {
			for sx in sx0 ..< sx1 {
				pixel := fb.color[sy * fb.width + sx]
				sum_r += (pixel >> 16) & 0xFF
				sum_g += (pixel >> 8) & 0xFF
				sum_b += pixel & 0xFF
				count += 1
			}
		}
		return sum_r / count, sum_g / count, sum_b / count
	}

	for cy in 0 ..< nrows {
		for cx in 0 ..< ncols {
			rgb: [2]u32
			for sub in 0 ..< 2 {
				gy := cy * 2 + sub
				if cx < origin_x || cx >= origin_x + used_w || gy < origin_y || gy >= origin_y + used_h {
					rgb[sub] = bar_rgb
					continue
				}
				rel_x := cx - origin_x
				rel_y := gy - origin_y
				sx0 := rel_x * fb.width / used_w
				sx1 := max(sx0 + 1, (rel_x + 1) * fb.width / used_w)
				sy0 := rel_y * fb.height / used_h
				sy1 := max(sy0 + 1, (rel_y + 1) * fb.height / used_h)
				sx1 = min(sx1, fb.width)
				sy1 = min(sy1, fb.height)
				r, g, b := sample_box(fb, sx0, sy0, sx1, sy1)
				rgb[sub] = (r << 16) | (g << 8) | b
			}

			index := (cy * ncols + cx) * 2
			top_key := pack_rgb_sentinel(rgb[0])
			bot_key := pack_rgb_sentinel(rgb[1])
			if p.prev[index] == top_key && p.prev[index + 1] == bot_key {
				continue
			}
			p.prev[index] = top_key
			p.prev[index + 1] = bot_key

			if cur_x != cx || cur_y != cy {
				fmt.sbprintf(builder, "\x1b[%d;%dH", cy + 1, cx + 1)
				cur_x, cur_y = cx, cy
			}
			if last_fg != top_key {
				fmt.sbprintf(
					builder,
					"\x1b[38;2;%d;%d;%dm",
					(rgb[0] >> 16) & 0xFF,
					(rgb[0] >> 8) & 0xFF,
					rgb[0] & 0xFF,
				)
				last_fg = top_key
			}
			if last_bg != bot_key {
				fmt.sbprintf(
					builder,
					"\x1b[48;2;%d;%d;%dm",
					(rgb[1] >> 16) & 0xFF,
					(rgb[1] >> 8) & 0xFF,
					rgb[1] & 0xFF,
				)
				last_bg = bot_key
			}
			strings.write_string(builder, "▀")
			cur_x += 1
			if cur_x >= ncols {
				cur_x = -1
			}
		}
	}
}
