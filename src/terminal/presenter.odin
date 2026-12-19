package presenter

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "src:memory"

// Quadrant glyphs indexed by the foreground subpixel mask. Bits: 1=top-left,
// 2=top-right, 4=bottom-left (bit 8, bottom-right, is always background, so
// every two-color partition of a 2x2 block is representable).
@(private = "file")
QUADRANT_GLYPHS := [8]string{" ", "▘", "▝", "▀", "▖", "▌", "▞", "▛"}

// Candidate preference order (ties resolve to the earliest entry).
@(private = "file")
CANDIDATE_MASKS := [8]int{0, 3, 5, 1, 2, 4, 6, 7}

// Glyph repertoire. Quadrant doubles horizontal detail; Half uses only
// space and the upper half block (safest on terminals that render block
// glyphs from fonts with imperfect cell alignment).
Glyph_Mode :: enum {
	Quadrant,
	Half,
}

// Upper bound on render pixels so huge terminals stay interactive.
MAX_RENDER_PIXELS :: 480_000

// Stateful terminal presenter: scratch subpixel grid plus the previous
// frame's per-cell keys for diff emission. Resize reallocates/zeroes the
// key table, forcing a full redraw.
Presenter :: struct {
	prev:      []u64,
	sub:       []u32,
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
	if p.sub != nil {
		delete(p.sub, p.allocator)
		p.sub = nil
	}

	p.cols = 0
	p.rows = 0
}

// Forces the next encode to redraw every cell.
presenter_reset :: proc(p: ^Presenter) {
	p.cols = 0
	p.rows = 0
}

// Effective cell grid: the last terminal row is reserved because writing
// its final cell would scroll the screen and desync the diff state.
presenter_grid :: proc(cols, rows: int) -> (ncols, nrows: int) {
	ncols = max(cols, 1)
	nrows = max(rows, 1)
	if nrows > 1 {
		nrows -= 1
	}
	return ncols, nrows
}

// Render resolution that fills the cell grid without letterboxing, with
// roughly 2x2 supersampling per quadrant subpixel (capped by
// MAX_RENDER_PIXELS). `cell_aspect` is cell height / cell width.
presenter_render_size :: proc(cols, rows: int, cell_aspect: f32) -> (width, height: int) {
	ncols, nrows := presenter_grid(cols, rows)
	r := cell_aspect > 0 ? cell_aspect : 2
	phys_w := f32(ncols)
	phys_h := f32(nrows) * r
	pixel := f32(0.25)
	for {
		w := phys_w / pixel
		h := phys_h / pixel
		if w * h <= f32(MAX_RENDER_PIXELS) {
			break
		}
		pixel *= 1.1
	}

	width = max(int(math.ceil(phys_w / pixel)), 32)
	height = max(int(math.ceil(phys_h / pixel)), 24)
	width += width & 1
	height += height & 1
	return width, height
}

@(private = "file")
unpack_rgb :: proc(color: u32) -> [3]int {
	return {int((color >> 16) & 0xFF), int((color >> 8) & 0xFF), int(color & 0xFF)}
}

@(private = "file")
pack_rgb :: proc(rgb: [3]int) -> u32 {
	return u32(rgb[0] << 16 | rgb[1] << 8 | rgb[2])
}

@(private = "file")
mean_rgb :: proc(colors: [4][3]int, mask: int, want: bool) -> ([3]int, int) {
	sum: [3]int
	count := 0
	for i in 0 ..< 4 {
		in_mask := (mask >> uint(i)) & 1 == 1
		if in_mask != want {
			continue
		}

		sum += colors[i]
		count += 1
	}
	if count == 0 {
		return {}, 0
	}
	return {
			(sum[0] + count / 2) / count,
			(sum[1] + count / 2) / count,
			(sum[2] + count / 2) / count,
		},
		count
}

@(private = "file")
square_error :: proc(a, b: [3]int) -> int {
	dr := a[0] - b[0]
	dg := a[1] - b[1]
	db := a[2] - b[2]
	return dr * dr + dg * dg + db * db
}

// Picks the glyph mask and fg/bg colors minimizing squared error for one
// 2x2 subpixel block (TL, TR, BL, BR).
@(private = "file")
choose_cell :: proc(colors: [4][3]int, mode: Glyph_Mode) -> (mask: int, fg, bg: u32) {
	best_error := max(int)
	best_mask := 0
	best_fg: [3]int
	best_bg: [3]int
	candidates := CANDIDATE_MASKS
	count := len(candidates)
	if mode == .Half {
		count = 2 // uniform and upper-half only
	}
	for candidate in candidates[:count] {
		fg_mean, _ := mean_rgb(colors, candidate, true)
		bg_mean, _ := mean_rgb(colors, candidate, false)
		total := 0
		for i in 0 ..< 4 {
			if (candidate >> uint(i)) & 1 == 1 {
				total += square_error(colors[i], fg_mean)
			} else {
				total += square_error(colors[i], bg_mean)
			}
		}
		if total < best_error {
			best_error = total
			best_mask = candidate
			best_fg = fg_mean
			best_bg = bg_mean
		}
	}
	if best_mask == 0 {
		return 0, 0, pack_rgb(best_bg)
	}
	return best_mask, pack_rgb(best_fg), pack_rgb(best_bg)
}

// Averages the source rectangle in linear light (gamma-correct), returning
// the sRGB byte triple packed as 0x00RRGGBB.
@(private = "file")
box_average :: proc(fb: ^memory.Framebuffer, sx0, sy0, sx1, sy1: int) -> u32 {
	count := (sx1 - sx0) * (sy1 - sy0)
	if count == 1 {
		return fb.color[sy0 * fb.width + sx0] & 0x00FF_FFFF
	}

	sum_r, sum_g, sum_b: f32
	for sy in sy0 ..< sy1 {
		for sx in sx0 ..< sx1 {
			pixel := fb.color[sy * fb.width + sx]
			sum_r += memory.srgb_byte_to_linear((pixel >> 16) & 0xFF)
			sum_g += memory.srgb_byte_to_linear((pixel >> 8) & 0xFF)
			sum_b += memory.srgb_byte_to_linear(pixel & 0xFF)
		}
	}

	inv := 1 / f32(count)
	r := memory.quantize_channel(memory.linear_to_srgb(sum_r * inv) * 255)
	g := memory.quantize_channel(memory.linear_to_srgb(sum_g * inv) * 255)
	b := memory.quantize_channel(memory.linear_to_srgb(sum_b * inv) * 255)
	return (min(r, 255) << 16) | (min(g, 255) << 8) | min(b, 255)
}

// Encodes one framebuffer into true-color ANSI quadrant-block cells
// appended to `builder`. Each cell shows a 2x2 subpixel block with the best
// two-color partition glyph. The framebuffer is fitted preserving aspect
// using `cell_aspect` (cell height / cell width, ~2 for typical fonts),
// letterboxed with the framebuffer corner color, and downscaled by
// linear-light box averaging. Only cells whose glyph/colors changed since
// the previous encode are emitted (with explicit cursor moves); an
// unchanged frame appends nothing.
encode_frame :: proc(
	p: ^Presenter,
	fb: ^memory.Framebuffer,
	cols, rows: int,
	cell_aspect: f32,
	mode: Glyph_Mode,
	builder: ^strings.Builder,
) {
	if fb.width < 1 || fb.height < 1 || len(fb.color) == 0 {
		return
	}

	ncols, nrows := presenter_grid(cols, rows)
	r := cell_aspect > 0 ? cell_aspect : 2
	cell_count := ncols * nrows
	if ncols != p.cols || nrows != p.rows {
		if len(p.prev) < cell_count {
			if p.prev != nil {
				delete(p.prev, p.allocator)
			}
			p.prev = make([]u64, cell_count, p.allocator)
		}

		slice.fill(p.prev[:cell_count], u64(0))
		p.cols = ncols
		p.rows = nrows
	}

	sw := ncols * 2
	sh := nrows * 2
	if len(p.sub) < sw * sh {
		if p.sub != nil {
			delete(p.sub, p.allocator)
		}
		p.sub = make([]u32, sw * sh, p.allocator)
	}

	// Aspect fit in cell-width units: grid is ncols wide and nrows*r tall;
	// a quadrant subpixel is 0.5 wide and r/2 tall.
	scale := min(f32(ncols) / f32(fb.width), f32(nrows) * r / f32(fb.height))
	used_w := clamp(int(math.round(f32(fb.width) * scale * 2)), 1, sw)
	used_h := clamp(int(math.round(f32(fb.height) * scale * 2 / r)), 1, sh)
	origin_x := (sw - used_w) / 2
	origin_y := (sh - used_h) / 2
	bar := fb.color[0] & 0x00FF_FFFF
	for gy in 0 ..< sh {
		for gx in 0 ..< sw {
			if gx < origin_x ||
			   gx >= origin_x + used_w ||
			   gy < origin_y ||
			   gy >= origin_y + used_h {
				p.sub[gy * sw + gx] = bar
				continue
			}

			rel_x := gx - origin_x
			rel_y := gy - origin_y
			sx0 := rel_x * fb.width / used_w
			sx1 := min(max(sx0 + 1, (rel_x + 1) * fb.width / used_w), fb.width)
			sy0 := rel_y * fb.height / used_h
			sy1 := min(max(sy0 + 1, (rel_y + 1) * fb.height / used_h), fb.height)
			p.sub[gy * sw + gx] = box_average(fb, sx0, sy0, sx1, sy1)
		}
	}

	cur_x, cur_y := -1, -1
	last_fg: u32 = 0x100_0000
	last_bg: u32 = 0x100_0000
	for cy in 0 ..< nrows {
		for cx in 0 ..< ncols {
			top := (cy * 2) * sw + cx * 2
			bottom := top + sw
			colors := [4][3]int {
				unpack_rgb(p.sub[top]),
				unpack_rgb(p.sub[top + 1]),
				unpack_rgb(p.sub[bottom]),
				unpack_rgb(p.sub[bottom + 1]),
			}

			mask, fg, bg := choose_cell(colors, mode)
			key := u64(1) << 63 | u64(mask) << 48 | u64(fg) << 24 | u64(bg)
			index := cy * ncols + cx
			if p.prev[index] == key {
				continue
			}

			p.prev[index] = key
			if cur_x != cx || cur_y != cy {
				fmt.sbprintf(builder, "\x1b[%d;%dH", cy + 1, cx + 1)
				cur_x, cur_y = cx, cy
			}
			if mask != 0 && fg != last_fg {
				fmt.sbprintf(
					builder,
					"\x1b[38;2;%d;%d;%dm",
					(fg >> 16) & 0xFF,
					(fg >> 8) & 0xFF,
					fg & 0xFF,
				)
				last_fg = fg
			}
			if bg != last_bg {
				fmt.sbprintf(
					builder,
					"\x1b[48;2;%d;%d;%dm",
					(bg >> 16) & 0xFF,
					(bg >> 8) & 0xFF,
					bg & 0xFF,
				)
				last_bg = bg
			}

			strings.write_string(builder, QUADRANT_GLYPHS[mask])
			cur_x += 1
			if cur_x >= ncols {
				cur_x = -1
			}
		}
	}
}
