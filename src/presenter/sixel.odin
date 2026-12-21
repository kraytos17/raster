package presenter

import "core:fmt"
import "core:slice"
import "core:strings"
import "src:memory"

// Sixel encoder: median-cut palette (<=256 colors) with Floyd-Steinberg
// serpentine dithering, band/RLE emission. Operates on the tonemapped
// display framebuffer resampled to px_w x px_h. Builds into a scratch
// builder and appends to `builder` only on success.

@(private = "file")
Sixel_Box :: struct {
	start, end: int,
}

@(private = "file")
sixel_box_range :: proc(
	work: [][3]int,
	box: Sixel_Box,
) -> (
	lo, hi: [3]int,
	widest: int,
	widest_range: int,
) {
	lo = {255, 255, 255}
	hi = {0, 0, 0}
	for i in box.start ..< box.end {
		for c in 0 ..< 3 {
			lo[c] = min(lo[c], work[i][c])
			hi[c] = max(hi[c], work[i][c])
		}
	}

	widest_range = -1
	for c in 0 ..< 3 {
		if hi[c] - lo[c] > widest_range {
			widest_range = hi[c] - lo[c]
			widest = c
		}
	}
	return lo, hi, widest, widest_range
}

@(private = "file")
sixel_counting_sort :: proc(work, tmp: [][3]int, start, end, channel: int) {
	counts: [256]int
	for i in start ..< end {
		counts[clamp(work[i][channel], 0, 255)] += 1
	}

	positions: [256]int
	running := start
	for v in 0 ..< 256 {
		positions[v] = running
		running += counts[v]
	}
	for i in start ..< end {
		v := clamp(work[i][channel], 0, 255)
		tmp[positions[v]] = work[i]
		positions[v] += 1
	}
	copy(work[start:end], tmp[start:end])
}

sixel_encode_frame :: proc(
	builder: ^strings.Builder,
	fb: ^memory.Framebuffer,
	px_w, px_h: int,
	allocator := context.allocator,
) -> bool {
	if px_w < 1 || px_h < 1 || fb.width < 1 || fb.height < 1 {
		return false
	}

	count_px := px_w * px_h
	// Resample source RGB bytes.
	source := make([][3]int, count_px, allocator)
	defer delete(source, allocator)
	for dy in 0 ..< px_h {
		fy0 := f32(dy) * f32(fb.height) / f32(px_h)
		fy1 := f32(dy + 1) * f32(fb.height) / f32(px_h)
		for dx in 0 ..< px_w {
			fx0 := f32(dx) * f32(fb.width) / f32(px_w)
			fx1 := f32(dx + 1) * f32(fb.width) / f32(px_w)
			rgb := box_average_frac(fb, fx0, fy0, fx1, fy1)
			source[dy * px_w + dx] = {
				int((rgb >> 16) & 0xFF),
				int((rgb >> 8) & 0xFF),
				int(rgb & 0xFF),
			}
		}
	}

	// Median-cut palette over a strided sample of the source.
	stride := max(1, count_px / 65536)
	sampled := make([dynamic][3]int, 0, count_px / stride + 1, allocator)
	defer delete(sampled)
	for i := 0; i < count_px; i += stride {
		append(&sampled, source[i])
	}

	work := make([][3]int, len(sampled), allocator)
	defer delete(work, allocator)
	copy(work, sampled[:])
	tmp := make([][3]int, len(work), allocator)
	defer delete(tmp, allocator)

	boxes := make([dynamic]Sixel_Box, 0, 256, allocator)
	defer delete(boxes)
	append(&boxes, Sixel_Box{0, len(work)})
	for len(boxes) < 256 {
		best_index := -1
		best_population := 0
		best_channel := 0
		for bi in 0 ..< len(boxes) {
			box := boxes[bi]
			population := box.end - box.start
			if population < 2 {
				continue
			}

			_, _, widest, widest_range := sixel_box_range(work, box)
			if widest_range > 0 && population > best_population {
				best_index = bi
				best_population = population
				best_channel = widest
			}
		}
		if best_index < 0 {
			break
		}

		box := boxes[best_index]
		sixel_counting_sort(work, tmp, box.start, box.end, best_channel)
		count := box.end - box.start
		split := box.start + max(1, min(count - 1, count / 2))
		boxes[best_index] = {box.start, split}
		append(&boxes, Sixel_Box{})
		for i := len(boxes) - 1; i > best_index + 1; i -= 1 {
			boxes[i] = boxes[i - 1]
		}
		boxes[best_index + 1] = {split, box.end}
	}

	palette: [256][3]int
	palette_count := len(boxes)
	for bi in 0 ..< palette_count {
		box := boxes[bi]
		sum: [3]int
		for i in box.start ..< box.end {
			sum += work[i]
		}

		n := box.end - box.start
		for c in 0 ..< 3 {
			palette[bi][c] = (sum[c] + n / 2) / n
		}
	}

	// Quantized index lookup cache over RGB555 keys.
	cache := make([]i16, 32768, allocator)
	defer delete(cache, allocator)
	for i in 0 ..< len(cache) {
		cache[i] = -1
	}

	nearest_cached :: proc(
		cache: []i16,
		palette: [256][3]int,
		palette_count: int,
		r, g, b: int,
	) -> int {
		key := ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
		if cache[key] >= 0 {
			return int(cache[key])
		}

		best := 0
		best_err := max(int)
		for pi in 0 ..< palette_count {
			dr := r - palette[pi][0]
			dg := g - palette[pi][1]
			db := b - palette[pi][2]
			err := 30 * dr * dr + 59 * dg * dg + 11 * db * db
			if err < best_err {
				best_err = err
				best = pi
				if err == 0 {
					break
				}
			}
		}

		cache[key] = i16(best)
		return best
	}

	// Floyd-Steinberg serpentine mapping into palette indices.
	indices := make([]u8, count_px, allocator)
	defer delete(indices, allocator)
	workf := make([][3]f32, count_px, allocator)
	defer delete(workf, allocator)
	for i in 0 ..< count_px {
		workf[i] = {f32(source[i][0]), f32(source[i][1]), f32(source[i][2])}
	}
	for y in 0 ..< px_h {
		dir := 1 if y % 2 == 0 else -1
		for step in 0 ..< px_w {
			x := step if dir == 1 else px_w - 1 - step
			i := y * px_w + x
			r := int(clamp(workf[i][0] + 0.5, 0, 255))
			g := int(clamp(workf[i][1] + 0.5, 0, 255))
			b := int(clamp(workf[i][2] + 0.5, 0, 255))
			pi := nearest_cached(cache, palette, palette_count, r, g, b)
			indices[i] = u8(pi)
			err_r := workf[i][0] - f32(palette[pi][0])
			err_g := workf[i][1] - f32(palette[pi][1])
			err_b := workf[i][2] - f32(palette[pi][2])
			neighbors := [4]struct {
				dx, dy: int,
				weight: f32,
			}{{dir, 0, 7.0 / 16}, {-dir, 1, 3.0 / 16}, {0, 1, 5.0 / 16}, {dir, 1, 1.0 / 16}}
			for nb in neighbors {
				nx := x + nb.dx
				ny := y + nb.dy
				if nx < 0 || nx >= px_w || ny < 0 || ny >= px_h {
					continue
				}

				ni := ny * px_w + nx
				workf[ni][0] += err_r * nb.weight
				workf[ni][1] += err_g * nb.weight
				workf[ni][2] += err_b * nb.weight
			}
		}
	}

	used: [256]bool
	for idx in indices {
		used[idx] = true
	}

	scratch := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&scratch)
	fmt.sbprintf(&scratch, "\x1bPq\"1;1;%d;%d", px_w, px_h)
	for pi in 0 ..< palette_count {
		if !used[pi] {
			continue
		}
		fmt.sbprintf(
			&scratch,
			"#%d;2;%d;%d;%d",
			pi,
			(palette[pi][0] * 100 + 127) / 255,
			(palette[pi][1] * 100 + 127) / 255,
			(palette[pi][2] * 100 + 127) / 255,
		)
	}

	band_count := (px_h + 5) / 6
	for band in 0 ..< band_count {
		if band > 0 {
			strings.write_byte(&scratch, '-')
		}

		in_band: [256]bool
		band_colors: [dynamic]int
		y0 := band * 6
		y1 := min(y0 + 6, px_h)
		for y in y0 ..< y1 {
			for x in 0 ..< px_w {
				ci := int(indices[y * px_w + x])
				if !in_band[ci] {
					in_band[ci] = true
					append(&band_colors, ci)
				}
			}
		}

		slice.sort(band_colors[:])
		for ci in band_colors {
			fmt.sbprintf(&scratch, "#%d", ci)
			run_char: byte = 0
			run_len := 0
			flush_run :: proc(scratch: ^strings.Builder, ch: byte, run: int) {
				if run == 0 {
					return
				}
				if run >= 4 {
					fmt.sbprintf(scratch, "!%d", run)
				} else {
					for _ in 0 ..< run {
						strings.write_byte(scratch, ch)
					}
					return
				}
				strings.write_byte(scratch, ch)
			}
			for x in 0 ..< px_w {
				bits: u8 = 0
				for row in 0 ..< 6 {
					y := y0 + row
					if y < px_h && int(indices[y * px_w + x]) == ci {
						bits |= 1 << uint(row)
					}
				}

				ch := byte(63 + bits)
				if ch == run_char {
					run_len += 1
				} else {
					flush_run(&scratch, run_char, run_len)
					run_char = ch
					run_len = 1
				}
			}
			flush_run(&scratch, run_char, run_len)
			// Return x to band start for the next color in this band.
			strings.write_byte(&scratch, '$')
		}
		delete(band_colors)
	}

	strings.write_string(&scratch, "\x1b\\")
	strings.write_string(builder, strings.to_string(scratch))
	return true
}
