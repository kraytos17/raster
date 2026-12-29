package tiled

import "src:executor"
import "src:framebuffer"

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

// `framebuffer.tonemap` split into row bands across the renderer's workers.
tonemap :: proc(fb: ^framebuffer.Framebuffer, renderer: ^Renderer) {
	ctx := Tonemap_Ctx {
		fb = fb,
	}
	executor.execute_rows(
		Tonemap_Ctx,
		&renderer.state.executor,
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

// `framebuffer.supersample_rows` split into row bands across the renderer's
// workers.
supersample :: proc(fb: ^framebuffer.Framebuffer, out: []u32, renderer: ^Renderer) {
	ctx := Supersample_Ctx {
		fb  = fb,
		out = out,
	}
	executor.execute_rows(
		Supersample_Ctx,
		&renderer.state.executor,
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
// with the average, in row bands across the renderer's workers.
accumulate :: proc(acc: ^framebuffer.Accumulator, pixels: []u32, renderer: ^Renderer) {
	ctx := Accumulate_Ctx {
		acc    = acc,
		pixels = pixels,
	}
	executor.execute_rows(
		Accumulate_Ctx,
		&renderer.state.executor,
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

// Smooths the edges of the tonemapped image. The result belongs to `renderer`
// and is valid until the next call; `fb` is unchanged. False if out of memory.
antialias :: proc(fb: ^framebuffer.Framebuffer, renderer: ^Renderer) -> (pixels: []u32, ok: bool) {
	bands := (fb.height + PRESENT_BAND_ROWS - 1) / PRESENT_BAND_ROWS
	strips := bands * framebuffer.luma_strip_length(fb.width, PRESENT_BAND_ROWS)
	if resize(&renderer.antialiased, fb.width * fb.height) != nil ||
	   resize(&renderer.lumas, strips) != nil {
		return nil, false
	}
	ctx := Antialias_Ctx {
		fb    = fb,
		lumas = renderer.lumas[:],
		out   = renderer.antialiased[:],
	}
	executor.execute_rows(
		Antialias_Ctx,
		&renderer.state.executor,
		fb.height,
		PRESENT_BAND_ROWS,
		&ctx,
		antialias_band_worker,
	)
	return renderer.antialiased[:], true
}
