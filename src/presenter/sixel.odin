package presenter

import "base:runtime"
import "core:strings"
import "src:memory"
import "src:render/tiled"

// Sixel encoder: median-cut palette (<=256 colors) reused across frames,
// 8x8 ordered dithering through an RGB555 lookup table, and band/RLE
// emission with the six-row bands encoded independently. Operates on the
// tonemapped display framebuffer resampled to px_w x px_h.

// Frames a palette and its lookup table stay in use.
@(private = "file")
PALETTE_LIFETIME :: 30

@(private = "file")
TABLE_CHUNKS :: 32

@(private = "file")
BAYER := [8][8]int {
	{0, 32, 8, 40, 2, 34, 10, 42},
	{48, 16, 56, 24, 50, 18, 58, 26},
	{12, 44, 4, 36, 14, 46, 6, 38},
	{60, 28, 52, 20, 62, 30, 54, 22},
	{3, 35, 11, 43, 1, 33, 9, 41},
	{51, 19, 59, 27, 49, 17, 57, 25},
	{15, 47, 7, 39, 13, 45, 5, 37},
	{63, 31, 55, 23, 61, 29, 53, 21},
}

@(private = "file")
Sixel_Box :: struct {
	start, end:    int,
	widest, range: int,
}

@(private = "file")
Sixel_Band :: struct {
	out:     strings.Builder,
	indices: [dynamic]u8, // px_w x 6
	masks:   [dynamic]u8, // one px_w row of sixel bits per color slot
	used:    [256]bool,
}

// Caller-owned scratch and palette, reused across frames.
Sixel_State :: struct {
	width, height: int,
	age:           int, // frames encoded with the current palette
	palette:       [256][3]int,
	palette_count: int,
	table:         [32768]u8,
	source:        [dynamic][3]u8,
	work, tmp:     [dynamic][3]int,
	boxes:         [dynamic]Sixel_Box,
	bands:         [dynamic]Sixel_Band,
	allocator:     runtime.Allocator,
}

sixel_state_init :: proc(allocator := context.allocator) -> ^Sixel_State {
	state := new(Sixel_State, allocator)
	state.allocator = allocator
	state.source = make([dynamic][3]u8, allocator)
	state.work = make([dynamic][3]int, allocator)
	state.tmp = make([dynamic][3]int, allocator)
	state.boxes = make([dynamic]Sixel_Box, allocator)
	state.bands = make([dynamic]Sixel_Band, allocator)
	return state
}

sixel_state_destroy :: proc(state: ^Sixel_State) {
	for &band in state.bands {
		strings.builder_destroy(&band.out)
		delete(band.indices)
		delete(band.masks)
	}

	delete(state.bands)
	delete(state.source)
	delete(state.work)
	delete(state.tmp)
	delete(state.boxes)
	free(state, state.allocator)
}

@(private = "file")
Sixel_Ctx :: struct {
	state:      ^Sixel_State,
	fb:         ^memory.Framebuffer,
	px_w, px_h: int,
}

@(private = "file")
resample_band :: proc(c: ^Sixel_Ctx, band: int) {
	direct := c.px_w == c.fb.width && c.px_h == c.fb.height
	for dy in band * 6 ..< min(band * 6 + 6, c.px_h) {
		fy0 := f32(dy) * f32(c.fb.height) / f32(c.px_h)
		fy1 := f32(dy + 1) * f32(c.fb.height) / f32(c.px_h)
		for dx in 0 ..< c.px_w {
			rgb: u32
			if direct {
				rgb = c.fb.color[dy * c.px_w + dx]
			} else {
				fx0 := f32(dx) * f32(c.fb.width) / f32(c.px_w)
				fx1 := f32(dx + 1) * f32(c.fb.width) / f32(c.px_w)
				rgb = box_average_frac(c.fb, fx0, fy0, fx1, fy1)
			}
			c.state.source[dy * c.px_w + dx] = {u8(rgb >> 16), u8(rgb >> 8), u8(rgb)}
		}
	}
}

@(private = "file")
measure_box :: proc(work: [][3]int, start, end: int) -> Sixel_Box {
	lo := [3]int{255, 255, 255}
	hi: [3]int
	for i in start ..< end {
		for c in 0 ..< 3 {
			lo[c] = min(lo[c], work[i][c])
			hi[c] = max(hi[c], work[i][c])
		}
	}

	box := Sixel_Box {
		start = start,
		end   = end,
		range = -1,
	}
	for c in 0 ..< 3 {
		if hi[c] - lo[c] > box.range {
			box.range = hi[c] - lo[c]
			box.widest = c
		}
	}
	return box
}

@(private = "file")
counting_sort :: proc(work, tmp: [][3]int, start, end, channel: int) {
	counts: [256]int
	for i in start ..< end {
		counts[work[i][channel]] += 1
	}

	positions: [256]int
	running := start
	for v in 0 ..< 256 {
		positions[v] = running
		running += counts[v]
	}
	for i in start ..< end {
		v := work[i][channel]
		tmp[positions[v]] = work[i]
		positions[v] += 1
	}
	copy(work[start:end], tmp[start:end])
}

// Median-cut palette over a strided sample of the source.
@(private = "file")
build_palette :: proc(state: ^Sixel_State) {
	stride := max(1, len(state.source) / 65536)
	clear(&state.work)
	for i := 0; i < len(state.source); i += stride {
		color := state.source[i]
		append(&state.work, [3]int{int(color.x), int(color.y), int(color.z)})
	}

	resize(&state.tmp, len(state.work))
	work := state.work[:]
	boxes := &state.boxes
	clear(boxes)
	append(boxes, measure_box(work, 0, len(work)))
	for len(boxes) < 256 {
		best := -1
		best_population := 0
		for box, i in boxes {
			population := box.end - box.start
			if population >= 2 && box.range > 0 && population > best_population {
				best, best_population = i, population
			}
		}
		if best < 0 {
			break
		}

		box := boxes[best]
		counting_sort(work, state.tmp[:], box.start, box.end, box.widest)
		count := box.end - box.start
		split := box.start + max(1, min(count - 1, count / 2))
		boxes[best] = measure_box(work, box.start, split)
		inject_at(boxes, best + 1, measure_box(work, split, box.end))
	}

	state.palette_count = len(boxes)
	for box, i in boxes {
		sum: [3]int
		for color in work[box.start:box.end] {
			sum += color
		}

		n := box.end - box.start
		for c in 0 ..< 3 {
			state.palette[i][c] = (sum[c] + n / 2) / n
		}
	}
}

// Nearest palette entry for the center of every RGB555 cell.
@(private = "file")
fill_table_chunk :: proc(c: ^Sixel_Ctx, chunk: int) {
	state := c.state
	size := len(state.table) / TABLE_CHUNKS
	for key in chunk * size ..< (chunk + 1) * size {
		r := (key >> 10) << 3 | 4
		g := ((key >> 5) & 31) << 3 | 4
		b := (key & 31) << 3 | 4
		best := 0
		best_error := max(int)
		for i in 0 ..< state.palette_count {
			dr := r - state.palette[i][0]
			dg := g - state.palette[i][1]
			db := b - state.palette[i][2]
			error := 30 * dr * dr + 59 * dg * dg + 11 * db * db
			if error < best_error {
				best, best_error = i, error
			}
		}
		state.table[key] = u8(best)
	}
}

@(private = "file")
write_run :: proc(out: ^strings.Builder, ch: byte, run: int) {
	if run >= 4 {
		strings.write_byte(out, '!')
		write_uint(out, run)
		strings.write_byte(out, ch)
		return
	}
	for _ in 0 ..< run {
		strings.write_byte(out, ch)
	}
}

// Dithers one band to palette indices and writes its color layers.
@(private = "file")
encode_band :: proc(c: ^Sixel_Ctx, index: int) {
	state := c.state
	band := &state.bands[index]
	strings.builder_reset(&band.out)
	band.used = {}
	rows := min(6, c.px_h - index * 6)
	resize(&band.indices, c.px_w * rows)
	for row in 0 ..< rows {
		y := index * 6 + row
		for x in 0 ..< c.px_w {
			color := state.source[y * c.px_w + x]
			offset := (BAYER[y & 7][x & 7] - 32) >> 4
			r := clamp(int(color.x) + offset, 0, 255)
			g := clamp(int(color.y) + offset, 0, 255)
			b := clamp(int(color.z) + offset, 0, 255)
			entry := state.table[(r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)]
			band.indices[row * c.px_w + x] = entry
			band.used[entry] = true
		}
	}

	slot: [256]int
	slots := 0
	for used, color in band.used {
		if used {
			slot[color] = slots
			slots += 1
		}
	}

	resize(&band.masks, slots * c.px_w)
	for &mask in band.masks {
		mask = 0
	}
	for row in 0 ..< rows {
		for x in 0 ..< c.px_w {
			color := band.indices[row * c.px_w + x]
			band.masks[slot[color] * c.px_w + x] |= 1 << uint(row)
		}
	}
	for used, color in band.used {
		if !used {
			continue
		}

		strings.write_byte(&band.out, '#')
		write_uint(&band.out, color)
		run_char: byte = 0
		run := 0
		for bits in band.masks[slot[color] * c.px_w:][:c.px_w] {
			ch := 63 + bits
			if ch == run_char {
				run += 1
				continue
			}

			write_run(&band.out, run_char, run)
			run_char, run = ch, 1
		}

		write_run(&band.out, run_char, run)
		// Return to the band start for the next color.
		strings.write_byte(&band.out, '$')
	}
}

sixel_encode_frame :: proc(
	builder: ^strings.Builder,
	fb: ^memory.Framebuffer,
	px_w, px_h: int,
	state: ^Sixel_State,
	executor: ^tiled.Tile_Executor = nil,
) -> bool {
	if px_w < 1 || px_h < 1 || fb.width < 1 || fb.height < 1 {
		return false
	}

	band_count := (px_h + 5) / 6
	for len(state.bands) < band_count {
		append(
			&state.bands,
			Sixel_Band {
				out = strings.builder_make(state.allocator),
				indices = make([dynamic]u8, state.allocator),
				masks = make([dynamic]u8, state.allocator),
			},
		)
	}

	resize(&state.source, px_w * px_h)
	ctx := Sixel_Ctx {
		state = state,
		fb    = fb,
		px_w  = px_w,
		px_h  = px_h,
	}

	presenter_dispatch(Sixel_Ctx, executor, band_count, &ctx, resample_band)
	if state.width != px_w || state.height != px_h || state.age >= PALETTE_LIFETIME {
		build_palette(state)
		presenter_dispatch(Sixel_Ctx, executor, TABLE_CHUNKS, &ctx, fill_table_chunk)
		state.width, state.height, state.age = px_w, px_h, 0
	}

	state.age += 1
	presenter_dispatch(Sixel_Ctx, executor, band_count, &ctx, encode_band)
	strings.write_string(builder, "\x1bPq\"1;1;")
	write_uint(builder, px_w)
	strings.write_byte(builder, ';')
	write_uint(builder, px_h)
	for i in 0 ..< state.palette_count {
		used := false
		for band in state.bands[:band_count] {
			used |= band.used[i]
		}
		if !used {
			continue
		}

		strings.write_byte(builder, '#')
		write_uint(builder, i)
		strings.write_string(builder, ";2")
		for c in 0 ..< 3 {
			strings.write_byte(builder, ';')
			write_uint(builder, (state.palette[i][c] * 100 + 127) / 255)
		}
	}
	for band, i in state.bands[:band_count] {
		if i > 0 {
			strings.write_byte(builder, '-')
		}
		strings.write_string(builder, strings.to_string(band.out))
	}

	strings.write_string(builder, "\x1b\\")
	return true
}
