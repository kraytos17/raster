package presenter

import "core:math"
import "src:memory"
import "src:memory/texture"

// Quadrant glyphs indexed by the foreground subpixel mask. Bits: 1=top-left,
// 2=top-right, 4=bottom-left (bit 8, bottom-right, is always background, so
// every two-color partition of a 2x2 block is representable).
@(private)
QUADRANT_GLYPHS := [8]string{" ", "▘", "▝", "▀", "▖", "▌", "▞", "▛"}

// Candidate preference order (ties resolve to the earliest entry).
@(private = "file")
CANDIDATE_MASKS := [8]int{0, 3, 5, 1, 2, 4, 6, 7}

@(private)
Downsample_Ctx :: struct {
	p:                                  ^Presenter,
	fb:                                 ^memory.Framebuffer,
	sw:                                 int,
	origin_x, origin_y, used_w, used_h: int,
	bar:                                u32,
	box_x, box_y:                       int, // whole pixels per subpixel, 0 = fractional
}

@(private)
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

@(private)
Cell_Ctx :: struct {
	p:                       ^Presenter,
	ncols, sub_w, sub_h, sw: int,
	mode:                    Glyph_Mode,
}

// Cell key: bit 63 set, glyph bits at 48, fg at 24, bg at 0.
@(private)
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
