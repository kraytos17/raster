package presenter

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "src:memory"
import "src:memory/texture"
import "src:render/tiled"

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
// glyphs from fonts with imperfect cell alignment); Braille gives 2x4
// dotted subpixels (highest glyph resolution, dotted look). Sextant
// glyphs are deliberately not offered: font coverage is poor.
Glyph_Mode :: enum {
	Quadrant,
	Half,
	Braille,
}

sub_dims :: proc(mode: Glyph_Mode) -> (sub_w, sub_h: int) {
	switch mode {
	case .Half:
		return 1, 2
	case .Quadrant:
		return 2, 2
	case .Braille:
		return 2, 4
	}
	return 2, 2
}

// Upper bound on render pixels so huge terminals stay interactive.
MAX_RENDER_PIXELS :: 480_000

// Stateful terminal presenter: scratch subpixel grid plus the previous
// frame's per-cell keys for diff emission. Resize reallocates/zeroes the
// key table, forcing a full redraw.
Presenter :: struct {
	prev:      []u64,
	cells:     []u64,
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
	if p.cells != nil {
		delete(p.cells, p.allocator)
		p.cells = nil
	}

	p.cols = 0
	p.rows = 0
}

// Runs `count` independent work items on the executor, or inline without one.
@(private)
presenter_dispatch :: proc(
	$Ctx: typeid,
	executor: ^tiled.Tile_Executor,
	count: int,
	ctx: ^Ctx,
	work: proc(ctx: ^Ctx, index: int),
) {
	if executor == nil {
		for index in 0 ..< count {
			work(ctx, index)
		}
		return
	}
	tiled.executor_execute(Ctx, executor, count, ctx, work)
}

@(private = "file")
Downsample_Ctx :: struct {
	p:                                  ^Presenter,
	fb:                                 ^memory.Framebuffer,
	sw:                                 int,
	origin_x, origin_y, used_w, used_h: int,
	bar:                                u32,
	box_x, box_y:                       int, // whole pixels per subpixel, 0 = fractional
}

@(private = "file")
downsample_row :: proc(c: ^Downsample_Ctx, gy: int) {
	for gx in 0 ..< c.sw {
		if gx < c.origin_x ||
		   gx >= c.origin_x + c.used_w ||
		   gy < c.origin_y ||
		   gy >= c.origin_y + c.used_h {
			c.p.sub[gy * c.sw + gx] = c.bar
			continue
		}

		rel_x := gx - c.origin_x
		rel_y := gy - c.origin_y
		if c.box_x > 0 && c.box_y > 0 {
			c.p.sub[gy * c.sw + gx] = box_average_whole(
				c.fb,
				rel_x * c.box_x,
				rel_y * c.box_y,
				c.box_x,
				c.box_y,
			)
			continue
		}

		fx0 := f32(rel_x) * f32(c.fb.width) / f32(c.used_w)
		fx1 := f32(rel_x + 1) * f32(c.fb.width) / f32(c.used_w)
		fy0 := f32(rel_y) * f32(c.fb.height) / f32(c.used_h)
		fy1 := f32(rel_y + 1) * f32(c.fb.height) / f32(c.used_h)
		c.p.sub[gy * c.sw + gx] = box_average_frac(c.fb, fx0, fy0, fx1, fy1)
	}
}

@(private = "file")
Cell_Ctx :: struct {
	p:                       ^Presenter,
	ncols, sub_w, sub_h, sw: int,
	mode:                    Glyph_Mode,
}

// Cell key: bit 63 set, glyph bits at 48, fg at 24, bg at 0.
@(private = "file")
choose_cell_row :: proc(c: ^Cell_Ctx, cy: int) {
	for cx in 0 ..< c.ncols {
		colors_all: [8][3]int
		for sy in 0 ..< c.sub_h {
			for sx in 0 ..< c.sub_w {
				colors_all[sy * c.sub_w + sx] = unpack_rgb(
					c.p.sub[(cy * c.sub_h + sy) * c.sw + cx * c.sub_w + sx],
				)
			}
		}

		bits, fg, bg := choose_cell(colors_all, c.sub_w, c.sub_h, c.mode)
		c.p.cells[cy * c.ncols + cx] = u64(1) << 63 | u64(bits) << 48 | u64(fg) << 24 | u64(bg)
	}
}

// Zero-padded three-digit strings for 0..999.
@(private = "file")
digits3: [1000][3]u8

@(init, private = "file")
init_digits3 :: proc "contextless" () {
	context = {}
	for value in 0 ..< 1000 {
		digits3[value] = {u8('0' + value / 100), u8('0' + value / 10 % 10), u8('0' + value % 10)}
	}
}

// write_uint for values below 1000, without leading zeros.
@(private = "file")
write_small_uint :: proc(builder: ^strings.Builder, value: int) {
	if value >= 1000 {
		write_uint(builder, value)
		return
	}

	digits := digits3[value][:]
	if value >= 100 {
		strings.write_bytes(builder, digits)
	} else if value >= 10 {
		strings.write_bytes(builder, digits[1:])
	} else {
		strings.write_bytes(builder, digits[2:])
	}
}

@(private)
write_uint :: proc(builder: ^strings.Builder, value: int) {
	digits: [20]u8
	at := len(digits)
	rest := value
	for {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
		rest /= 10
		if rest == 0 {
			break
		}
	}
	strings.write_bytes(builder, digits[at:])
}

@(private = "file")
write_color :: proc(builder: ^strings.Builder, prefix: string, color: u32) {
	strings.write_string(builder, prefix)
	write_small_uint(builder, int((color >> 16) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int((color >> 8) & 0xFF))
	strings.write_byte(builder, ';')
	write_small_uint(builder, int(color & 0xFF))
	strings.write_byte(builder, 'm')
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

// Aspect fit of a fb_w x fb_h framebuffer into the effective cell grid at
// sub_w x sub_h subpixels per cell, in subpixel units. Pass raw terminal
// cols/rows (the bottom-row reserve is applied internally via
// presenter_grid). For image protocols use sub_w = sub_h = 1, where the
// returned units are cells.
presenter_fit :: proc(
	fb_w, fb_h: int,
	cols, rows: int,
	cell_aspect: f32,
	sub_w, sub_h: int,
) -> (
	origin_x, origin_y, used_w, used_h: int,
) {
	ncols, nrows := presenter_grid(cols, rows)
	r := cell_aspect > 0 ? cell_aspect : 2
	sw := ncols * sub_w
	sh := nrows * sub_h
	scale := min(f32(ncols) / f32(fb_w), f32(nrows) * r / f32(fb_h))
	used_w = clamp(int(math.round(f32(fb_w) * scale * f32(sub_w))), 1, sw)
	used_h = clamp(int(math.round(f32(fb_h) * scale * f32(sub_h) / r)), 1, sh)
	origin_x = (sw - used_w) / 2
	origin_y = (sh - used_h) / 2
	return origin_x, origin_y, used_w, used_h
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
mean_rgb :: proc(colors: [8][3]int, n: int, mask: int, want: bool) -> ([3]int, int) {
	sum: [3]int
	count := 0
	for i in 0 ..< n {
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

// The candidate mask with the least weighted squared error against its two
// rounded means, from per-mask subset sums and sums of squares. For one
// channel sum (x - m)^2 over a subset is sumsq - 2*m*sum + count*m*m, exact
// in integers, so each candidate costs O(1) after the tables above.
@(private = "file")
best_partition :: proc(
	sums, squares: [16][3]int,
	counts: [16]int,
	total_mask: int,
	candidates: []int,
) -> (
	mask: int,
	fg, bg: [3]int,
) {
	weights := [3]int{30, 59, 11}
	best_error := max(int)
	for candidate in candidates {
		fg_count := counts[candidate]
		bg_count := counts[total_mask] - fg_count
		fg_mean, bg_mean: [3]int
		total := 0
		for ch in 0 ..< 3 {
			fg_sum := sums[candidate][ch]
			bg_sum := sums[total_mask][ch] - fg_sum
			if fg_count > 0 {
				fg_mean[ch] = (fg_sum + fg_count / 2) / fg_count
			}
			if bg_count > 0 {
				bg_mean[ch] = (bg_sum + bg_count / 2) / bg_count
			}
			error :=
				squares[candidate][ch] -
				2 * fg_mean[ch] * fg_sum +
				fg_count * fg_mean[ch] * fg_mean[ch] +
				(squares[total_mask][ch] - squares[candidate][ch]) -
				2 * bg_mean[ch] * bg_sum +
				bg_count * bg_mean[ch] * bg_mean[ch]
			total += weights[ch] * error
		}
		if total < best_error {
			best_error = total
			mask = candidate
			fg = fg_mean
			bg = bg_mean
		}
	}
	return
}

// Picks the glyph mask and fg/bg colors minimizing weighted squared error
// for one cell's subpixels (row-major). Returns mode-specific mask bits:
// Half/Quadrant use quadrant-mask space (Half: 0 or 3), Braille returns
// the dot mask (bit i = subpixel i in row-major order).
@(private = "file")
choose_cell :: proc(
	colors: [8][3]int,
	sub_w, sub_h: int,
	mode: Glyph_Mode,
) -> (
	bits: int,
	fg, bg: u32,
) {
	n := sub_w * sub_h
	if mode == .Braille {
		lum: [8]int
		total_lum := 0
		for i in 0 ..< n {
			lum[i] = 299 * colors[i][0] + 587 * colors[i][1] + 114 * colors[i][2]
			total_lum += lum[i]
		}

		mask := 0
		for i in 0 ..< n {
			if lum[i] * n >= total_lum {
				mask |= 1 << uint(i)
			}
		}

		fg_mean, fg_count := mean_rgb(colors, n, mask, true)
		bg_mean, bg_count := mean_rgb(colors, n, mask, false)
		if fg_count == 0 {
			fg_mean = bg_mean
		}
		if bg_count == 0 {
			bg_mean = fg_mean
		}

		dot_bits := 0
		dot_map := [8]int{0, 3, 1, 4, 2, 5, 6, 7}
		for i in 0 ..< n {
			if (mask >> uint(i)) & 1 == 1 {
				dot_bits |= 1 << uint(dot_map[i])
			}
		}
		return dot_bits, pack_rgb(fg_mean), pack_rgb(bg_mean)
	}

	// Subset sums over the n subpixels, built from the lowest set bit.
	sums, squares: [16][3]int
	counts: [16]int
	for mask in 1 ..< 1 << uint(n) {
		bit := 0
		for (1 << uint(bit)) != mask & -mask {
			bit += 1
		}

		prev := mask - (1 << uint(bit))
		counts[mask] = counts[prev] + 1
		for ch in 0 ..< 3 {
			value := colors[bit][ch]
			sums[mask][ch] = sums[prev][ch] + value
			squares[mask][ch] = squares[prev][ch] + value * value
		}
	}

	total_mask := (1 << uint(n)) - 1
	if mode == .Half {
		// Two-subpixel space: uniform (0) and top-only (1), mapped to
		// quadrant-mask values 0 and 3 for glyph-table indexing.
		half_candidates := [2]int{0, 1}
		best_bit, best_fg, best_bg := best_partition(
			sums,
			squares,
			counts,
			total_mask,
			half_candidates[:],
		)
		if best_bit == 0 {
			return 0, 0, pack_rgb(best_bg)
		}
		return 3, pack_rgb(best_fg), pack_rgb(best_bg)
	}

	best_mask, best_fg, best_bg := best_partition(
		sums,
		squares,
		counts,
		total_mask,
		CANDIDATE_MASKS[:],
	)
	if best_mask == 0 {
		return 0, 0, pack_rgb(best_bg)
	}
	return best_mask, pack_rgb(best_fg), pack_rgb(best_bg)
}

// box_average_frac for a rectangle of whole pixels: every weight is 1, and
// the sums accumulate in the same row-major order.
@(private = "file")
box_average_whole :: proc(fb: ^memory.Framebuffer, x0, y0, box_x, box_y: int) -> u32 {
	sum_r, sum_g, sum_b: f32
	for sy in y0 ..< y0 + box_y {
		base := sy * fb.width
		for sx in x0 ..< x0 + box_x {
			pixel := fb.color[base + sx]
			sum_r += texture.srgb_byte_to_linear((pixel >> 16) & 0xFF)
			sum_g += texture.srgb_byte_to_linear((pixel >> 8) & 0xFF)
			sum_b += texture.srgb_byte_to_linear(pixel & 0xFF)
		}
	}

	inv := 1 / f32(box_x * box_y)
	r := texture.encode_srgb_byte(sum_r * inv)
	g := texture.encode_srgb_byte(sum_g * inv)
	b := texture.encode_srgb_byte(sum_b * inv)
	return (min(r, 255) << 16) | (min(g, 255) << 8) | min(b, 255)
}

// Averages the source rectangle in linear light (gamma-correct) with exact
// fractional pixel coverage weights, returning the sRGB byte triple packed
// as 0x00RRGGBB. Rectangles are clamped to the framebuffer; empty results
// sample the clamped corner pixel.
@(private)
box_average_frac :: proc(fb: ^memory.Framebuffer, fx0, fy0, fx1, fy1: f32) -> u32 {
	x0 := max(fx0, 0)
	y0 := max(fy0, 0)
	x1 := min(fx1, f32(fb.width))
	y1 := min(fy1, f32(fb.height))
	if x1 <= x0 || y1 <= y0 {
		cx := clamp(int(fx0), 0, fb.width - 1)
		cy := clamp(int(fy0), 0, fb.height - 1)
		return fb.color[cy * fb.width + cx] & 0x00FF_FFFF
	}

	sum_r, sum_g, sum_b, total: f32
	for sy in int(y0) ..< int(math.ceil(y1)) {
		wy := min(fy1, f32(sy + 1)) - max(fy0, f32(sy))
		if wy <= 0 {
			continue
		}
		for sx in int(x0) ..< int(math.ceil(x1)) {
			wx := min(fx1, f32(sx + 1)) - max(fx0, f32(sx))
			if wx <= 0 {
				continue
			}

			w := wx * wy
			pixel := fb.color[sy * fb.width + sx]
			sum_r += texture.srgb_byte_to_linear((pixel >> 16) & 0xFF) * w
			sum_g += texture.srgb_byte_to_linear((pixel >> 8) & 0xFF) * w
			sum_b += texture.srgb_byte_to_linear(pixel & 0xFF) * w
			total += w
		}
	}

	inv := 1 / total
	r := texture.encode_srgb_byte(sum_r * inv)
	g := texture.encode_srgb_byte(sum_g * inv)
	b := texture.encode_srgb_byte(sum_b * inv)
	return (min(r, 255) << 16) | (min(g, 255) << 8) | min(b, 255)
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
encode_frame :: proc(
	p: ^Presenter,
	fb: ^memory.Framebuffer,
	cols, rows: int,
	cell_aspect: f32,
	mode: Glyph_Mode,
	builder: ^strings.Builder,
	executor: ^tiled.Tile_Executor = nil,
	fit_width := 0,
	fit_height := 0,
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

	sub_w, sub_h := sub_dims(mode)
	sw := ncols * sub_w
	sh := nrows * sub_h
	if len(p.sub) < sw * sh {
		if p.sub != nil {
			delete(p.sub, p.allocator)
		}
		p.sub = make([]u32, sw * sh, p.allocator)
	}

	origin_x, origin_y, used_w, used_h := presenter_fit(
		fit_width if fit_width > 0 else fb.width,
		fit_height if fit_height > 0 else fb.height,
		cols,
		rows,
		r,
		sub_w,
		sub_h,
	)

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

	presenter_dispatch(Downsample_Ctx, executor, sh, &downsample, downsample_row)
	if len(p.cells) < cell_count {
		if p.cells != nil {
			delete(p.cells, p.allocator)
		}
		p.cells = make([]u64, cell_count, p.allocator)
	}
	cells := Cell_Ctx {
		p     = p,
		ncols = ncols,
		sub_w = sub_w,
		sub_h = sub_h,
		sw    = sw,
		mode  = mode,
	}

	presenter_dispatch(Cell_Ctx, executor, nrows, &cells, choose_cell_row)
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
			bits := int((key >> 48) & 0x7FFF)
			fg := u32(key >> 24) & 0xFF_FFFF
			bg := u32(key) & 0xFF_FFFF
			if cur_x != cx || cur_y != cy {
				strings.write_string(builder, "\x1b[")
				write_small_uint(builder, cy + 1)
				strings.write_byte(builder, ';')
				write_small_uint(builder, cx + 1)
				strings.write_byte(builder, 'H')
				cur_x, cur_y = cx, cy
			}
			if bits != 0 && fg != last_fg {
				write_color(builder, "\x1b[38;2;", fg)
				last_fg = fg
			}
			if bg != last_bg {
				write_color(builder, "\x1b[48;2;", bg)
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
