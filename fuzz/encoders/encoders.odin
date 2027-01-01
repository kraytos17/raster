package encoders_fuzz

import common "../common"
import "core:encoding/base64"
import "core:strings"
import "src:executor"
import "src:framebuffer"
import "src:term/cells"
import "src:term/escape"
import "src:term/kitty"
import "src:term/sixel"
import "src:tools/decode"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	if len(data) == 0 {
		return
	}

	r := common.reader(data)
	_ = common.next_byte(&r)
	switch data[0] % 3 {
	case 0:
		cells_case(&r)
	case 1:
		sixel_case(&r)
	case:
		kitty_case(&r)
	}
}

@(private = "file")
cells_states: [3]cells.State

@(private = "file")
cells_ready: bool

cells_case :: proc(r: ^common.Reader) {
	if !cells_ready {
		for &state in cells_states {
			state = cells.init()
		}
		cells_ready = true
	}
	for mode in cells.Mode {
		sub_w, sub_h := cells.sub_dims(mode)
		cols, rows, size := 6, 3, 4
		if sub_w > size || sub_h > 2 * size {
			continue
		}

		box_w, box_h := size / sub_w, 2 * size / sub_h
		width, height := cols * size, rows * 2 * size
		source := make([]u32, width * height)
		first := u32(common.uint_value(r, 3))
		second := u32(common.uint_value(r, 3))
		for &pixel, i in source {
			x, y := i % width / box_w, i / width / box_h
			pixel = first if (x + y / 2 + y) % 3 == 0 else second
		}
		frame := framebuffer.Framebuffer {
			width  = width,
			height = height,
			color  = source,
		}

		pres := cells.init()
		defer cells.destroy(&pres)

		out := strings.builder_make()
		cells.encode(&pres, &frame, cols, rows + 1, 2, mode, &out)
		screen := decode.parse(strings.to_string(out))
		common.require(screen.cols == cols && screen.rows == rows, "decoded grid size")
		pixels, out_w, out_h := decode.screen_pixels(screen, 1)
		wrong := 0
		for pixel, i in pixels {
			x := i % out_w * width / out_w
			y := i / out_w * height / out_h
			wrong += 1 if pixel != source[y * width + x] else 0
		}

		common.require(wrong == 0, "cells round trip is lossless")
		delete(pixels)
		decode.screen_destroy(&screen)
		strings.builder_destroy(&out)
		delete(source)
	}
}

sixel_case :: proc(r: ^common.Reader) {
	width := common.int_value(r, 1, 16)
	height := common.int_value(r, 1, 16)
	pixels := make([]u32, width * height)
	defer delete(pixels)
	for &pixel in pixels {
		pixel = u32(common.uint_value(r, 3))
	}
	frame := framebuffer.Framebuffer {
		width  = width,
		height = height,
		color  = pixels,
	}

	@(static) both: ^sixel.State
	if both == nil {
		both = sixel.init()
	}

	a := strings.builder_make()
	defer strings.builder_destroy(&a)
	common.require(
		sixel.encode_frame(&a, &frame, 2 * width, 2 * height, both),
		"sixel encodes serially",
	)

	// One set of threads for the whole run: starting them dominates otherwise.
	@(static) workers: executor.Executor
	@(static) started: bool
	if !started {
		common.require(executor.init(&workers, 4), "executor starts")
		started = true
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	common.require(
		sixel.encode_frame(&b, &frame, 2 * width, 2 * height, both, &workers),
		"sixel encodes threaded",
	)
	common.require(strings.to_string(a) == strings.to_string(b), "sixel serial and threaded agree")
}

kitty_case :: proc(r: ^common.Reader) {
	length := common.int_value(r, 0, 9000)
	payload := make([]byte, length)
	defer delete(payload)
	for &b in payload {
		b = common.next_byte(r)
	}

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	kitty.encode_frame(&builder, payload, 7, 2, 2, escape.Rect{x = 0, y = 0, w = 2, h = 2})
	encoded := strings.to_string(builder)
	joined := strings.builder_make()
	defer strings.builder_destroy(&joined)

	rest := encoded
	for {
		start := strings.index(rest, "\x1b_G")
		if start < 0 {
			break
		}

		rest = rest[start + 3:]
		end := strings.index(rest, "\x1b\\")
		if end < 0 {
			break
		}

		_, _, payload_part := strings.partition(rest[:end], ";")
		strings.write_string(&joined, payload_part)
		rest = rest[end + 2:]
	}
	if length == 0 {
		common.require(!strings.contains(encoded, "\x1b_G"), "empty payload emits no command")
		return
	}
	decoded, dec_err := base64.decode(
		strings.to_string(joined),
		allocator = context.temp_allocator,
	)

	common.require(dec_err == nil, "kitty payload decodes")
	common.require(len(decoded) == length, "kitty payload length round trips")
	for b, i in payload {
		common.require(decoded[i] == b, "kitty payload bytes round trip")
	}
}
