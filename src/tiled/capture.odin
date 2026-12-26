package tiled

import "src:executor"
import "src:framebuffer"
import "src:texture"

@(private = "file")
CAPTURE_BAND_ROWS :: 16

// Levels with fewer rows than this are not worth waking the workers for.
@(private = "file")
CAPTURE_PARALLEL_ROWS :: 4 * CAPTURE_BAND_ROWS

@(private = "file")
Capture_Ctx :: struct {
	fb:    ^framebuffer.Framebuffer,
	tex:   ^texture.Texture,
	level: int,
}

@(private = "file")
capture_band_worker :: proc(ctx: ^Capture_Ctx, band: int) {
	first := band * CAPTURE_BAND_ROWS
	last := min(first + CAPTURE_BAND_ROWS, ctx.tex.levels[ctx.level].height)
	capture_rows(ctx, first, last)
}

// Level 0 is copied from the frame, every other level filtered from the one
// above.
@(private = "file")
capture_rows :: proc(ctx: ^Capture_Ctx, first, last: int) {
	if ctx.level > 0 {
		texture.mip_rows(ctx.tex, ctx.level, first, last)
		return
	}

	fb := ctx.fb
	begin, end := first * fb.width, last * fb.width
	texels := ctx.tex.levels[0].texels
	if fb.hdr == nil {
		copy(texels[begin:end], fb.color[begin:end])
		return
	}
	for i in begin ..< end {
		r := u32(clamp(fb.hdr[i * 3], 0, 1) * 255 + 0.5)
		g := u32(clamp(fb.hdr[i * 3 + 1], 0, 1) * 255 + 0.5)
		b := u32(clamp(fb.hdr[i * 3 + 2], 0, 1) * 255 + 0.5)
		texels[i] = 0xFF000000 | r << 16 | g << 8 | b
	}
}

// A mipmapped copy of the frame so far, for screen-space transmission sampling.
// HDR values are clamped to [0, 1]. The renderer owns the texture, which stays
// valid until the next capture.
capture_frame :: proc(
	renderer: ^Renderer,
	fb: ^framebuffer.Framebuffer,
) -> (
	^texture.Texture,
	bool,
) {
	tex := &renderer.captured
	if len(tex.levels) == 0 ||
	   tex.levels[0].width != fb.width ||
	   tex.levels[0].height != fb.height {
		texture.destroy(tex)
		allocator := renderer.antialiased.allocator
		blank := make([]u32, fb.width * fb.height, allocator)
		defer delete(blank, allocator)

		created, err := texture.init(fb.width, fb.height, blank, allocator = allocator)
		if err != .None {
			return nil, false
		}
		tex^ = created
	}
	ctx := Capture_Ctx {
		fb  = fb,
		tex = tex,
	}
	for level in 0 ..< len(tex.levels) {
		ctx.level = level
		rows := tex.levels[level].height
		if rows < CAPTURE_PARALLEL_ROWS {
			capture_rows(&ctx, 0, rows)
			continue
		}

		bands := (rows + CAPTURE_BAND_ROWS - 1) / CAPTURE_BAND_ROWS
		executor.execute(Capture_Ctx, &renderer.state.executor, bands, &ctx, capture_band_worker)
	}
	return tex, true
}
