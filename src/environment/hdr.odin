package environment

// Reader for Radiance .hdr pictures: RGBE pixels, run-length encoded or flat,
// stored from the top row down and left to right.

import "core:math"
import "core:strconv"
import "core:strings"
import "src:asset"
import "src:logs"

@(private = "file")
MAX_WIDTH :: 8192

@(private = "file")
MAX_HEIGHT :: 4096

// Linear R, G, B of every pixel, row by row from the top.
load_hdr :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	pixels: [][3]f32,
	width, height: int,
	err: asset.Error,
) {
	rest := string(data)
	first, has_first := strings.split_lines_iterator(&rest)
	if !has_first || first != "#?RADIANCE" && first != "#?RGBE" {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"hdr starts with %q, not #?RADIANCE or #?RGBE",
			first[:min(len(first), 32)],
		)
	}
	// Variables up to a blank line, then the resolution.
	for {
		line, ok := strings.split_lines_iterator(&rest)
		if !ok {
			return nil, 0, 0, asset.fail(
				.Image,
				.MalformedImage,
				"hdr header has no blank line at its end, in %d bytes",
				len(data),
			)
		}
		if strings.has_prefix(line, "FORMAT=") && line != "FORMAT=32-bit_rle_rgbe" {
			return nil, 0, 0, asset.fail(
				.Image,
				.UnsupportedFormat,
				"hdr has %q, only FORMAT=32-bit_rle_rgbe is supported",
				line[:min(len(line), 48)],
			)
		}
		if strings.has_prefix(line, "EXPOSURE=") {
			logs.debug(.Image, "hdr header %q is ignored", line[:min(len(line), 48)])
		}
		if line == "" {
			break
		}
	}

	resolution, _ := strings.split_lines_iterator(&rest)
	fields := strings.fields(resolution, context.temp_allocator)
	if len(fields) != 4 {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"hdr resolution %q has %d words, 4 are needed, as in -Y 512 +X 1024",
			resolution[:min(len(resolution), 48)],
			len(fields),
		)
	}
	if fields[0] != "-Y" || fields[2] != "+X" {
		return nil, 0, 0, asset.fail(
			.Image,
			.UnsupportedFormat,
			"hdr resolution %q has another orientation than -Y height +X width",
			resolution[:min(len(resolution), 48)],
		)
	}

	high, high_ok := strconv.parse_int(fields[1], 10)
	wide, wide_ok := strconv.parse_int(fields[3], 10)
	if !high_ok || !wide_ok || wide <= 0 || high <= 0 {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"hdr resolution %q: width and height must be whole numbers above 0",
			resolution[:min(len(resolution), 48)],
		)
	}
	if wide > MAX_WIDTH || high > MAX_HEIGHT {
		return nil, 0, 0, asset.fail(
			.Image,
			.UnsupportedFormat,
			"hdr is %dx%d pixels, at most %dx%d is supported",
			wide,
			high,
			MAX_WIDTH,
			MAX_HEIGHT,
		)
	}

	out, alloc_err := make([][3]f32, wide * high, allocator)
	if alloc_err != nil {
		return nil, 0, 0, asset.fail(
			.Image,
			.AllocationFailed,
			"no memory for %dx%d hdr pixels, %d MB: %v",
			wide,
			high,
			wide * high * size_of([3]f32) >> 20,
			alloc_err,
		)
	}

	row := make([][4]u8, wide, context.temp_allocator)
	bytes := transmute([]byte)rest
	for y in 0 ..< high {
		if !read_scanline(&bytes, row) {
			delete(out, allocator)
			return nil, 0, 0, asset.fail(
				.Image,
				.MalformedImage,
				"hdr row %d of %d is cut short or wrongly encoded, %d bytes were left for it",
				y,
				high,
				len(bytes),
			)
		}
		for texel, x in row {
			if texel.a != 0 {
				scale := math.ldexp(f32(1), int(texel.a) - (128 + 8))
				out[y * wide + x] = {f32(texel.r), f32(texel.g), f32(texel.b)} * scale
			}
		}
	}
	logs.debug(.Image, "hdr %dx%d from %d KB", wide, high, len(data) / 1024)
	return out, wide, high, .None
}

// Takes one row of RGBE pixels off the front of `data`.
@(private = "file")
read_scanline :: proc(data: ^[]byte, row: [][4]u8) -> bool {
	width := len(row)
	d := data^
	encoded :=
		width >= 8 &&
		width < 32768 &&
		len(d) >= 4 &&
		d[0] == 2 &&
		d[1] == 2 &&
		int(d[2]) << 8 | int(d[3]) == width
	if !encoded {
		if len(d) < width * 4 {
			return false
		}
		for &texel, x in row {
			texel = {d[x * 4], d[x * 4 + 1], d[x * 4 + 2], d[x * 4 + 3]}
		}
		data^ = d[width * 4:]
		return true
	}

	d = d[4:]
	// The four channels one after another, each in runs and literals.
	for channel in 0 ..< 4 {
		for x := 0; x < width; {
			if len(d) < 2 {
				return false
			}

			count := int(d[0])
			run := count > 128
			if run {
				count -= 128
			}
			if count == 0 || x + count > width || !run && len(d) < 1 + count {
				return false
			}
			for k in 0 ..< count {
				row[x + k][channel] = d[1] if run else d[1 + k]
			}

			x += count
			d = d[2 if run else 1 + count:]
		}
	}

	data^ = d
	return true
}
