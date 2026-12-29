package backdrop

// The scenery of a view kept for further pictures of it.

import "src:executor"
import "src:framebuffer"

// All the scenery of a view, kept for further pictures of it. Those are offset by
// less than a pixel, which scenery as smooth as this does not show. Free it with
// cache_destroy.
Cache :: struct {
	hdr:           [dynamic][3]f32, // as the HDR plane of a frame
	width, height: int,
	kept:          bool, // cleared by the caller when the view changes
}

cache_destroy :: proc(cache: ^Cache) {
	delete(cache.hdr)
	cache^ = {}
}

@(private)
Copy_Ctx :: struct {
	fb:  ^framebuffer.Framebuffer,
	hdr: [][3]f32, // the kept scenery
}

// Copies the kept scenery to where the depth plane shows nothing.
@(private)
copy_band :: proc(ctx: ^Copy_Ctx, first, last: int) {
	fb := ctx.fb
	width := fb.width
	for y in first ..< last {
		row := y * width
		depth := fb.depth[row:][:width]
		for x := 0; x < width; x += 1 {
			start := x
			for x < width && depth[x] == 0 {
				x += 1
			}

			from, to := row + start, row + x
			copy(fb.hdr[from:to], ctx.hdr[from:to])
		}
	}
}

// Draws behind the surfaces of `ctx.fb` from `cache`, filling that first if it does
// not hold this view. False if there is no memory for it.
@(private)
draw_kept :: proc(
	ctx: ^Backdrop_Ctx,
	cache: ^Cache,
	workers: ^executor.Executor,
	draw_band: proc(ctx: ^Backdrop_Ctx, first, last: int),
) -> bool {
	fb := ctx.fb
	if !cache.kept || cache.width != fb.width || cache.height != fb.height {
		if resize(&cache.hdr, fb.width * fb.height) != nil {
			cache.kept = false
			return false
		}
		plane := framebuffer.Framebuffer {
			width  = fb.width,
			height = fb.height,
			hdr    = cache.hdr[:],
		}

		all := ctx^
		all.fb, all.behind, all.jitter = &plane, false, {}
		executor.execute_rows(Backdrop_Ctx, workers, fb.height, BAND_ROWS, &all, draw_band, true)

		cache.width, cache.height = fb.width, fb.height
		cache.kept = !workers.stopped
	}

	kept := Copy_Ctx{fb, cache.hdr[:]}
	executor.execute_rows(Copy_Ctx, workers, fb.height, BAND_ROWS, &kept, copy_band, true)
	return true
}
