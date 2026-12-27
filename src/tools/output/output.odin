package output

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"

make_output_dir :: proc(dir: string) -> bool {
	err := os.make_directory_all(dir)
	if err != nil && err != .Exist {
		fmt.eprintfln("tools: could not create %s: %v", dir, os.error_string(err))
		return false
	}
	return true
}

output_path :: proc(dir, name: string) -> string {
	path, _ := filepath.join({dir, name}, context.temp_allocator)
	return path
}

write_file :: proc(path: string, data: []byte) -> bool {
	if err := os.write_entire_file(path, data); err != nil {
		fmt.eprintfln("tools: could not write %s: %v", path, os.error_string(err))
		return false
	}
	return true
}

// Writes an uncompressed 32-bit TGA with a bottom-left origin. `bgra` holds
// size * size pixels, bottom row first.
write_tga :: proc(path: string, size: int, bgra: [][4]u8) -> bool {
	header := [18]u8 {
		2  = 2, // uncompressed true-color
		12 = u8(size),
		13 = u8(size >> 8),
		14 = u8(size),
		15 = u8(size >> 8),
		16 = 32, // bits per pixel
		17 = 0x08, // 8 alpha bits, bottom-left origin
	}

	data := make([dynamic]byte, 0, len(header) + len(bgra) * 4, context.temp_allocator)
	append(&data, ..header[:])
	for &pixel in bgra {
		append(&data, ..pixel[:])
	}
	return write_file(path, data[:])
}

// Writes linear R,G,B as a Radiance .hdr picture of flat RGBE pixels, top row first.
write_hdr :: proc(path: string, width, height: int, pixels: [][3]f32) -> bool {
	data := make([dynamic]byte, context.temp_allocator)
	append(&data, "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n")
	append(&data, fmt.tprintf("-Y %d +X %d\n", height, width))
	for pixel in pixels {
		brightest := max(pixel.r, pixel.g, pixel.b)
		if brightest < 1e-32 {
			append(&data, 0, 0, 0, 0)
			continue
		}

		fraction, exponent := math.frexp(brightest)
		scale := fraction * 256 / brightest
		for value in pixel {
			append(&data, u8(min(value * scale + 0.5, 255)))
		}
		append(&data, u8(exponent + 128))
	}
	return write_file(path, data[:])
}

// Rounds a [0, 1] value to a byte, half up.
unorm_byte :: proc(value: f64) -> u8 {
	return u8(min(255, math.floor(clamp(value, 0, 1) * 255.0 + 0.5)))
}
