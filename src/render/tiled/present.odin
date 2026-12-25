package tiled

import "src:memory"

@(private = "file")
PRESENT_BAND_ROWS :: 16

@(private = "file")
Tonemap_Ctx :: struct {
	fb: ^memory.Framebuffer,
}

@(private = "file")
tonemap_band_worker :: proc(ctx: ^Tonemap_Ctx, band: int) {
	begin := band * PRESENT_BAND_ROWS
	memory.present_tonemap_rows(ctx.fb, begin, min(begin + PRESENT_BAND_ROWS, ctx.fb.height))
}

// `memory.present_tonemap` split into row bands across the renderer's workers.
present_tonemap_tiled :: proc(fb: ^memory.Framebuffer, renderer: ^Tile_Renderer) {
	ctx := Tonemap_Ctx {
		fb = fb,
	}
	bands := (fb.height + PRESENT_BAND_ROWS - 1) / PRESENT_BAND_ROWS
	executor_execute(Tonemap_Ctx, &renderer.state.executor, bands, &ctx, tonemap_band_worker)
}

@(private = "file")
Supersample_Ctx :: struct {
	fb:  ^memory.Framebuffer,
	out: []u32,
}

@(private = "file")
supersample_band_worker :: proc(ctx: ^Supersample_Ctx, band: int) {
	begin := band * PRESENT_BAND_ROWS
	end := min(begin + PRESENT_BAND_ROWS, ctx.fb.height / 2)
	memory.present_supersampled_rows(ctx.fb, ctx.out, begin, end)
}

// `memory.present_supersampled_rows` split into row bands across the renderer's
// workers.
present_supersampled_tiled :: proc(
	fb: ^memory.Framebuffer,
	out: []u32,
	renderer: ^Tile_Renderer,
) {
	ctx := Supersample_Ctx {
		fb  = fb,
		out = out,
	}
	bands := (fb.height / 2 + PRESENT_BAND_ROWS - 1) / PRESENT_BAND_ROWS
	executor_execute(
		Supersample_Ctx,
		&renderer.state.executor,
		bands,
		&ctx,
		supersample_band_worker,
	)
}

@(private = "file")
Antialias_Ctx :: struct {
	fb:  ^memory.Framebuffer,
	out: []u32,
}

@(private = "file")
antialias_band_worker :: proc(ctx: ^Antialias_Ctx, band: int) {
	begin := band * PRESENT_BAND_ROWS
	memory.antialias_rows(ctx.fb, ctx.out, begin, min(begin + PRESENT_BAND_ROWS, ctx.fb.height))
}

// Smooths the edges of the tonemapped image. The result belongs to `renderer`
// and is valid until the next call; `fb` is unchanged. False if out of memory.
antialias_tiled :: proc(
	fb: ^memory.Framebuffer,
	renderer: ^Tile_Renderer,
) -> (
	pixels: []u32,
	ok: bool,
) {
	if resize(&renderer.antialiased, fb.width * fb.height) != nil {
		return nil, false
	}

	ctx := Antialias_Ctx {
		fb  = fb,
		out = renderer.antialiased[:],
	}
	bands := (fb.height + PRESENT_BAND_ROWS - 1) / PRESENT_BAND_ROWS
	executor_execute(Antialias_Ctx, &renderer.state.executor, bands, &ctx, antialias_band_worker)
	return renderer.antialiased[:], true
}
