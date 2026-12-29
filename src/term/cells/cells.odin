package cells

import "core:math"
import "core:slice"
import "core:strings"
import executors "src:executor"
import "src:framebuffer"
import "src:term/escape"

// Glyph repertoire. Quadrant doubles horizontal detail; Half uses only
// space and the upper half block (safest on terminals that render block
// glyphs from fonts with imperfect cell alignment); Braille gives 2x4
// dotted subpixels (highest glyph resolution, dotted look). Sextant
// glyphs are deliberately not offered: font coverage is poor.
Mode :: enum {
	Quadrant,
	Half,
	Braille,
}

@(rodata)
SUB_DIMS := [Mode][2]int{.Quadrant = {2, 2}, .Half = {1, 2}, .Braille = {2, 4}}

@(rodata)
NEXT_MODE := [Mode]Mode{.Quadrant = .Braille, .Braille = .Half, .Half = .Quadrant}

@(rodata)
MODE_NAMES := [Mode]string{.Quadrant = "quad", .Half = "half", .Braille = "braille"}

// One cell's packed key: background, foreground, glyph bits, set flag.
Cell_Key :: bit_field u64 {
	bg:   u32 | 24,
	fg:   u32 | 24,
	bits: u16 | 15,
	set:  bool | 1,
}

#assert(size_of(Cell_Key) == size_of(u64))

sub_dims :: proc(mode: Mode) -> (sub_w, sub_h: int) {
	dims := SUB_DIMS[mode]
	return dims[0], dims[1]
}

// Upper bound on render pixels so huge terminals stay interactive.
MAX_RENDER_PIXELS :: 480_000

// Stateful terminal presenter: scratch subpixel grid plus the previous
// frame's per-cell keys for diff emission. Resize reallocates/zeroes the
// key table, forcing a full redraw.
State :: struct {
	prev:  [dynamic]u64,
	cells: [dynamic]u64,
	sub:   [dynamic]u32,
	cols:  int,
	rows:  int,
}

init :: proc(allocator := context.allocator) -> State {
	return {
		prev = make([dynamic]u64, allocator),
		cells = make([dynamic]u64, allocator),
		sub = make([dynamic]u32, allocator),
	}
}

destroy :: proc(p: ^State) {
	delete(p.prev)
	delete(p.sub)
	delete(p.cells)
	p.cols = 0
	p.rows = 0
}

// Forces the next encode to redraw every cell.
reset :: proc(p: ^State) {
	p.cols = 0
	p.rows = 0
}

// Effective cell grid: the last terminal row is reserved because writing
// its final cell would scroll the screen and desync the diff state.
grid :: proc(cols, rows: int) -> (ncols, nrows: int) {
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
render_size :: proc(cols, rows: int, cell_aspect: f32) -> (width, height: int) {
	ncols, nrows := grid(cols, rows)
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

// Aspect fit of a fb_w x fb_h framebuffer into the effective cell grid at
// sub_w x sub_h subpixels per cell, in subpixel units. Pass raw terminal
// cols/rows (the bottom-row reserve is applied internally via
// grid). For image protocols use sub_w = sub_h = 1, where the
// returned units are cells.
fit :: proc(
	fb_w, fb_h: int,
	cols, rows: int,
	cell_aspect: f32,
	sub_w, sub_h: int,
) -> escape.Rect {
	ncols, nrows := grid(cols, rows)
	r := cell_aspect > 0 ? cell_aspect : 2
	sw := ncols * sub_w
	sh := nrows * sub_h
	scale := min(f32(ncols) / f32(fb_w), f32(nrows) * r / f32(fb_h))
	used_w := clamp(int(math.round(f32(fb_w) * scale * f32(sub_w))), 1, sw)
	used_h := clamp(int(math.round(f32(fb_h) * scale * f32(sub_h) / r)), 1, sh)
	return {x = (sw - used_w) / 2, y = (sh - used_h) / 2, w = used_w, h = used_h}
}

// Encodes one framebuffer into true-color ANSI quadrant-block cells
// appended to `builder`. Each cell shows a 2x2 subpixel block with the best
// two-color partition glyph. The framebuffer is fitted preserving aspect
// using `cell_aspect` (cell height / cell width, ~2 for typical fonts),
// letterboxed with the framebuffer corner color, and downscaled by
// linear-light box averaging. Only cells whose glyph/colors changed since
// the previous encode are emitted (with explicit cursor moves); an
// unchanged frame appends nothing. A reduced-size `fb` passes the full size as
// `fit_width` and `fit_height`, so rounding never shifts the image.
encode :: proc(
	p: ^State,
	fb: ^framebuffer.Framebuffer,
	cols, rows: int,
	cell_aspect: f32,
	mode: Mode,
	builder: ^strings.Builder,
	executor: ^executors.Executor = nil,
	fit_width := 0,
	fit_height := 0,
) {
	if fb.width < 1 || fb.height < 1 || len(fb.color) == 0 {
		return
	}

	ncols, nrows := grid(cols, rows)
	r := cell_aspect > 0 ? cell_aspect : 2
	cell_count := ncols * nrows
	if ncols != p.cols || nrows != p.rows {
		if len(p.prev) < cell_count {
			resize(&p.prev, cell_count)
		}

		slice.fill(p.prev[:cell_count], u64(0))
		p.cols = ncols
		p.rows = nrows
	}

	sub_w, sub_h := sub_dims(mode)
	sw := ncols * sub_w
	sh := nrows * sub_h
	if len(p.sub) < sw * sh {
		resize(&p.sub, sw * sh)
	}

	rect := fit(
		fit_width if fit_width > 0 else fb.width,
		fit_height if fit_height > 0 else fb.height,
		cols,
		rows,
		r,
		sub_w,
		sub_h,
	)
	origin_x, origin_y, used_w, used_h := rect.x, rect.y, rect.w, rect.h

	// Whole source pixels per subpixel, when the fit divides evenly. The
	// fractional weights then are all exactly 1, so the whole-pixel average
	// below reproduces box_average_frac bit for bit.
	box_x := fb.width / used_w if used_w > 0 && fb.width % used_w == 0 else 0
	box_y := fb.height / used_h if used_h > 0 && fb.height % used_h == 0 else 0
	downsample := Downsample_Ctx {
		p        = p,
		fb       = fb,
		sw       = sw,
		origin_x = origin_x,
		origin_y = origin_y,
		used_w   = used_w,
		used_h   = used_h,
		bar      = fb.color[0] & 0x00FF_FFFF,
		box_x    = box_x,
		box_y    = box_y,
	}

	executors.dispatch(Downsample_Ctx, executor, sh, &downsample, downsample_row)
	if len(p.cells) < cell_count {
		resize(&p.cells, cell_count)
	}
	cells := Cell_Ctx {
		p     = p,
		ncols = ncols,
		sub_w = sub_w,
		sub_h = sub_h,
		sw    = sw,
		mode  = mode,
	}

	executors.dispatch(Cell_Ctx, executor, nrows, &cells, choose_cell_row)
	// A full redraw writes a bounded amount per cell; grow once up front
	// instead of reallocating through the emit loop.
	needed := strings.builder_len(builder^) + cell_count * 20
	if strings.builder_cap(builder^) < needed {
		_ = strings.builder_grow(builder, needed)
	}

	cur_x, cur_y := -1, -1
	last_fg: u32 = 0x100_0000
	last_bg: u32 = 0x100_0000
	for cy in 0 ..< nrows {
		for cx in 0 ..< ncols {
			index := cy * ncols + cx
			key := p.cells[index]
			if p.prev[index] == key {
				continue
			}

			p.prev[index] = key
			key_info := transmute(Cell_Key)key
			bits := int(key_info.bits)
			fg := key_info.fg
			bg := key_info.bg
			if cur_x != cx || cur_y != cy {
				escape.move_cursor(builder, cx, cy)
				cur_x, cur_y = cx, cy
			}
			if bits != 0 && fg != last_fg {
				escape.write_color(builder, escape.FG_COLOR, fg)
				last_fg = fg
			}
			if bg != last_bg {
				escape.write_color(builder, escape.BG_COLOR, bg)
				last_bg = bg
			}
			if mode == .Braille {
				rune_buf := [3]byte{0xE2, u8(0xA0 + ((bits >> 6) & 0x3)), u8(0x80 + (bits & 0x3F))}
				strings.write_bytes(builder, rune_buf[:])
			} else {
				strings.write_string(builder, QUADRANT_GLYPHS[bits])
			}

			cur_x += 1
			if cur_x >= ncols {
				cur_x = -1
			}
		}
	}
}
