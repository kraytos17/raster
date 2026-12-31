package post

import "base:runtime"
import "src:executor"
import "src:framebuffer"
import "src:texture"

@(private = "file")
PRESENT_BAND_ROWS :: 16

@(private = "file")
Tonemap_Ctx :: struct {
	fb: ^framebuffer.Framebuffer,
}

@(private = "file")
tonemap_band_worker :: proc(ctx: ^Tonemap_Ctx, first, last: int) {
	framebuffer.tonemap_rows(ctx.fb, first, last)
}

// `framebuffer.tonemap` split into row bands across the workers.
tonemap :: proc(fb: ^framebuffer.Framebuffer, workers: ^executor.Executor) {
	ctx := Tonemap_Ctx {
		fb = fb,
	}
	executor.execute_rows(
		Tonemap_Ctx,
		workers,
		fb.height,
		PRESENT_BAND_ROWS,
		&ctx,
		tonemap_band_worker,
	)
}

@(private = "file")
Supersample_Ctx :: struct {
	fb:  ^framebuffer.Framebuffer,
	out: []u32,
}

@(private = "file")
supersample_band_worker :: proc(ctx: ^Supersample_Ctx, first, last: int) {
	framebuffer.supersample_rows(ctx.fb, ctx.out, first, last)
}

// `framebuffer.supersample_rows` split into row bands across the workers.
supersample :: proc(fb: ^framebuffer.Framebuffer, out: []u32, workers: ^executor.Executor) {
	ctx := Supersample_Ctx {
		fb  = fb,
		out = out,
	}
	executor.execute_rows(
		Supersample_Ctx,
		workers,
		fb.height / 2,
		PRESENT_BAND_ROWS,
		&ctx,
		supersample_band_worker,
	)
}

@(private = "file")
Accumulate_Ctx :: struct {
	acc:    ^framebuffer.Accumulator,
	pixels: []u32,
}

@(private = "file")
accumulate_band_worker :: proc(ctx: ^Accumulate_Ctx, first, last: int) {
	framebuffer.accumulate_rows(ctx.acc, ctx.pixels, first, last)
}

// Adds one display image of the accumulator's size to it and replaces the image
// with the average, in row bands across the workers.
accumulate :: proc(acc: ^framebuffer.Accumulator, pixels: []u32, workers: ^executor.Executor) {
	ctx := Accumulate_Ctx {
		acc    = acc,
		pixels = pixels,
	}
	executor.execute_rows(
		Accumulate_Ctx,
		workers,
		acc.height,
		PRESENT_BAND_ROWS,
		&ctx,
		accumulate_band_worker,
	)
	acc.count += 1
}

@(private = "file")
Antialias_Ctx :: struct {
	fb:    ^framebuffer.Framebuffer,
	lumas: []u8, // a strip for each band
	out:   []u32,
}

@(private = "file")
antialias_band_worker :: proc(ctx: ^Antialias_Ctx, first, last: int) {
	length := framebuffer.luma_strip_length(ctx.fb.width, PRESENT_BAND_ROWS)
	strip := first / PRESENT_BAND_ROWS
	framebuffer.antialias_rows(ctx.fb, ctx.lumas[strip * length:][:length], ctx.out, first, last)
}

// Smooths the edges of the tonemapped image. The result belongs to `buffers`
// and is valid until the next call; `fb` is unchanged. False if out of memory.
antialias :: proc(
	fb: ^framebuffer.Framebuffer,
	buffers: ^Buffers,
	workers: ^executor.Executor,
) -> (
	pixels: []u32,
	ok: bool,
) {
	bands := (fb.height + PRESENT_BAND_ROWS - 1) / PRESENT_BAND_ROWS
	strips := bands * framebuffer.luma_strip_length(fb.width, PRESENT_BAND_ROWS)
	if resize(&buffers.antialiased, fb.width * fb.height) != nil ||
	   resize(&buffers.lumas, strips) != nil {
		return nil, false
	}
	ctx := Antialias_Ctx {
		fb    = fb,
		lumas = buffers.lumas[:],
		out   = buffers.antialiased[:],
	}
	executor.execute_rows(
		Antialias_Ctx,
		workers,
		fb.height,
		PRESENT_BAND_ROWS,
		&ctx,
		antialias_band_worker,
	)
	return buffers.antialiased[:], true
}

// Planes the passes keep from one frame to the next.
Buffers :: struct {
	antialiased: [dynamic]u32, // antialias output
	lumas:       [dynamic]u8, // brightness of its input
	occlusion:   Occlusion_Buffers,
	bloom:       Bloom_Buffers,
	captured:    texture.Texture, // capture_frame's copy
	allocator:   runtime.Allocator, // of the capture
}

init :: proc(buffers: ^Buffers, allocator := context.allocator) {
	buffers^ = {
		antialiased = make([dynamic]u32, allocator),
		lumas       = make([dynamic]u8, allocator),
		allocator   = allocator,
	}
}

destroy :: proc(buffers: ^Buffers) {
	delete(buffers.antialiased)
	delete(buffers.lumas)
	texture.destroy(&buffers.captured)
	occlusion_destroy(&buffers.occlusion)
	bloom_destroy(&buffers.bloom)
	buffers^ = {}
}
