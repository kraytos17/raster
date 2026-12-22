package tiled

import "src:memory"

@(private = "file")
TONEMAP_BAND_ROWS :: 16

@(private = "file")
Tonemap_Ctx :: struct {
	fb: ^memory.Framebuffer,
}

@(private = "file")
tonemap_band_worker :: proc(ctx: ^Tonemap_Ctx, band: int) {
	begin := band * TONEMAP_BAND_ROWS
	memory.present_tonemap_rows(ctx.fb, begin, min(begin + TONEMAP_BAND_ROWS, ctx.fb.height))
}

// `memory.present_tonemap` split into row bands across the renderer's workers.
present_tonemap_tiled :: proc(fb: ^memory.Framebuffer, renderer: ^Tile_Renderer) {
	ctx := Tonemap_Ctx {
		fb = fb,
	}
	bands := (fb.height + TONEMAP_BAND_ROWS - 1) / TONEMAP_BAND_ROWS
	executor_execute(Tonemap_Ctx, &renderer.state.executor, bands, &ctx, tonemap_band_worker)
}
