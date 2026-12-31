package images

import "base:runtime"
import "core:os"
import "core:testing"
import "src:asset"
import webps "src:images/webp"

// Grants `data` allocations, then none.
@(private = "file")
limited :: proc(left: ^int) -> runtime.Allocator {
	return {
		procedure = proc(
			data: rawptr,
			mode: runtime.Allocator_Mode,
			size, alignment: int,
			old_memory: rawptr,
			old_size: int,
			loc: runtime.Source_Code_Location,
		) -> (
			[]byte,
			runtime.Allocator_Error,
		) {
			left := (^int)(data)
			if mode == .Alloc || mode == .Alloc_Non_Zeroed {
				if left^ == 0 {
					return nil, .Out_Of_Memory
				}
				left^ -= 1
			}

			backing := context.allocator
			return backing.procedure(
				backing.data,
				mode,
				size,
				alignment,
				old_memory,
				old_size,
				loc,
			)
		},
		data = left,
	}
}

// Lossless 2x2 WebP.
@(private = "file", rodata)
WEBP := [?]u8 {
	82,
	73,
	70,
	70,
	62,
	0,
	0,
	0,
	87,
	69,
	66,
	80,
	86,
	80,
	56,
	76,
	49,
	0,
	0,
	0,
	47,
	1,
	64,
	0,
	16,
	31,
	32,
	16,
	32,
	156,
	152,
	20,
	41,
	81,
	64,
	66,
	228,
	136,
	37,
	254,
	223,
	34,
	36,
	32,
	100,
	51,
	253,
	15,
	38,
	8,
	72,
	8,
	207,
	101,
	185,
	96,
	30,
	201,
	179,
	4,
	217,
	0,
	101,
	170,
	48,
	139,
	232,
	127,
	236,
	0,
}

// A CMYK JPEG's four channels are colours, not RGBA, so it is not shown.
@(test)
test_cmyk_jpeg_is_rejected :: proc(t: ^testing.T) {
	data, read_err := os.read_entire_file("src/images/testdata_cmyk.jpg", context.temp_allocator)
	testing.expect_value(t, read_err, os.General_Error.None)
	if read_err != nil {
		return
	}
	pixels, _, _, err := decode(data)
	testing.expect_value(t, err, asset.Error.UnsupportedGltf)
	testing.expect(t, pixels == nil, "no pixels")
}

@(test)
test_running_out_of_memory_is_an_error :: proc(t: ^testing.T) {
	left := 0
	_, _, _, webp_err := webps.decode_webp(WEBP[:], limited(&left))
	testing.expect_value(t, webp_err, asset.Error.AllocationFailed)

	// The bytes of the picture, then its pixels.
	for granted in 0 ..= 1 {
		left = granted
		pixels, _, _, err := decode(WEBP[:], limited(&left))
		testing.expect_value(t, err, asset.Error.AllocationFailed)
		testing.expect(t, pixels == nil, "no pixels")
	}

	// The copy of the file that the decoder works on.
	left = 0
	_, _, _, png_err := decode({0xFF, 0xD8, 0, 0}, limited(&left))
	testing.expect_value(t, png_err, asset.Error.AllocationFailed)

	left = 2
	pixels, width, height, err := decode(WEBP[:], limited(&left))
	defer delete(pixels)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect_value(t, [2]int{width, height}, [2]int{2, 2})
}

@(test)
test_jpeg_with_a_huge_declared_size_is_rejected :: proc(t: ^testing.T) {
	// SOI, then a frame header declaring 65535 x 65535.
	header := [?]u8{0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 8, 0xFF, 0xFF, 0xFF, 0xFF, 1, 1, 0x11, 0}
	_, _, _, err := decode(header[:])
	testing.expect_value(t, err, asset.Error.UnsupportedGltf)
}
