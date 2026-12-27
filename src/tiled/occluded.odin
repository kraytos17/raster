package tiled

// Occlusion of whole triangles within a tile. One number is kept, the depth of
// the farthest pixel; it only grows nearer as triangles are drawn, so an outdated
// one is still safe and it need not follow every write.

import "core:simd"
import "src:framebuffer"
import "src:raster"
import "src:shade"

@(private)
Tile_Occlusion :: struct {
	farthest: f32, // reverse-Z, so the smallest value
	drawn:    int, // triangles since it was computed
}

// Triangles to draw between two looks at the depth plane.
@(private = "file")
REFRESH_INTERVAL :: 16

// Whether every pixel of the tile already shows something nearer than `tri`. If
// not, the triangle counts as drawn.
@(private)
tile_occludes :: #force_inline proc(
	occlusion: ^Tile_Occlusion,
	fb: ^framebuffer.Framebuffer,
	region: raster.Raster_Region,
	tri: ^shade.Pending_Triangle,
) -> bool {
	if occlusion.drawn == REFRESH_INTERVAL {
		occlusion.farthest = farthest_depth(fb, region)
		occlusion.drawn = 0
	}

	// The depth of a pixel may round to a little more than that of any corner.
	z := tri.z
	nearest := max(z[0], z[1], z[2])
	nearest += 32 * raster.HIZ_DEPTH_EPSILON * max(1, abs(z[0]) + abs(z[1]) + abs(z[2]))
	if nearest <= occlusion.farthest {
		return true
	}

	occlusion.drawn += 1
	return false
}

@(private = "file")
farthest_depth :: proc(fb: ^framebuffer.Framebuffer, region: raster.Raster_Region) -> f32 {
	F32x8 :: #simd[8]f32
	farthest := F32x8(max(f32))
	for y in region.min_y ..< region.max_y {
		row := fb.depth[y * fb.width + region.min_x:][:region.max_x - region.min_x]
		for len(row) >= 8 {
			farthest = simd.min(farthest, simd.from_slice(F32x8, row[:8]))
			row = row[8:]
		}
		for value in row {
			farthest = simd.min(farthest, F32x8(value))
		}
	}
	return simd.reduce_min(farthest)
}
