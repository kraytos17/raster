package tiled

import "core:slice"
import "core:testing"
import "src:framebuffer"
import "src:raster"
import "src:shade"

@(test)
test_tile_occludes_only_what_every_pixel_hides :: proc(t: ^testing.T) {
	// The second tile is cut off by the edge of the picture.
	fb, err := framebuffer.init(RASTER_TILE_SIZE + 11, RASTER_TILE_SIZE)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	for tile in 0 ..< 2 {
		region := tile_region(2, tile, fb.width, fb.height)
		slice.fill(fb.depth, 0)
		for y in region.min_y ..< region.max_y {
			slice.fill(fb.depth[y * fb.width:][region.min_x:region.max_x], 0.5)
		}

		behind := shade.Pending_Triangle {
			z = {0.3, 0.4, 0.49},
		}
		level := shade.Pending_Triangle {
			z = {0.3, 0.5, 0.4},
		}
		in_front := shade.Pending_Triangle {
			z = {0.1, 0.1, 0.51},
		}
		testing.expect(t, settled(&fb, region, &behind), "hidden everywhere")
		testing.expect(t, !settled(&fb, region, &level), "depths too close to tell")
		testing.expect(t, !settled(&fb, region, &in_front), "one corner in front")

		// One pixel to be seen through, the last one of the tile.
		fb.depth[(region.max_y - 1) * fb.width + region.max_x - 1] = 0.2
		testing.expect(t, !settled(&fb, region, &behind), "seen through a gap")
	}
}

// tile_occludes once it has looked at the depth plane.
@(private = "file")
settled :: proc(
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	tri: ^shade.Pending_Triangle,
) -> bool {
	occlusion: Tile_Occlusion
	nearest := shade.Pending_Triangle {
		z = {1, 1, 1},
	}
	for _ in 0 ..< 64 {
		if tile_occludes(&occlusion, fb, region, tri) {
			return true
		}
		tile_occludes(&occlusion, fb, region, &nearest)
	}
	return false
}
