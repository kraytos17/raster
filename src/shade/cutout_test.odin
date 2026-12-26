package shade

import "core:testing"
import "src:pbr"
import "src:raster"
import "src:texture"

@(private = "file")
SIZE :: 8

// A triangle covering the whole map at depth 0.5, with the uvs of `set`
// running from 0 to 1 across it.
@(private = "file")
cover :: proc(t: ^testing.T, set: int) -> Prepared_Triangle {
	setup, err := raster.make_screen_triangle(
		{0, 0},
		{0, 2 * SIZE},
		{2 * SIZE, 0},
		{1, 1, 1},
		{0.5, 0.5, 0.5},
	)
	testing.expect_value(t, err, raster.Setup_Error.None)
	tri := Prepared_Triangle {
		setup = setup,
	}
	offset := ATTR_UV1 if set == 1 else ATTR_UV
	tri.vertices[1].attrs[offset + 1] = 2
	tri.vertices[2].attrs[offset] = 2
	return tri
}

// Writes the holes of a texture whose left half has alpha 0 and right half
// `alpha` into a map that holds a nearer caster in its last texel.
@(private = "file")
expect_cutout :: proc(
	t: ^testing.T,
	set: int,
	cutout: Cutout,
	alpha: u32,
	region: raster.Raster_Region,
	solid: proc(x, y: int) -> bool,
	loc := #caller_location,
) {
	texels := []u32{0x00FFFFFF, alpha << 24, 0x00FFFFFF, alpha << 24}
	tex, err := texture.init(2, 2, texels)
	testing.expect_value(t, err, texture.Error.None, loc = loc)
	defer texture.destroy(&tex)
	tex.mag_filter = .Nearest

	cutout := cutout
	cutout.texture = &tex
	tri := cover(t, set)
	depth: [SIZE * SIZE]f32
	depth[SIZE * SIZE - 1] = 0.9
	rasterize_cutout(depth[:], SIZE, &tri, &cutout, region)
	for value, i in depth {
		x, y := i % SIZE, i / SIZE
		want: f32 = 0.5 if solid(x, y) else 0
		if i == SIZE * SIZE - 1 {
			want = 0.9
		}
		ok := abs(value - want) < 1e-6
		testing.expectf(t, ok, "(%d, %d): %v, not %v", x, y, value, want, loc = loc)
	}
}

@(test)
test_cutout_casts_only_its_solid_texels :: proc(t: ^testing.T) {
	right :: proc(x, y: int) -> bool { return x >= SIZE / 2 }
	left :: proc(x, y: int) -> bool { return x < SIZE / 2 }
	none :: proc(x, y: int) -> bool { return false }
	// Alpha exactly at the cutoff is solid.
	half := Cutout {
		alpha  = 1,
		cutoff = f32(128) / 255,
	}
	expect_cutout(t, 0, half, 128, raster.FULL_REGION, right)
	expect_cutout(t, 0, half, 127, raster.FULL_REGION, none)
	// The material's alpha multiplies the texel's.
	faded := half
	faded.alpha = 0.5
	expect_cutout(t, 0, faded, 255, raster.FULL_REGION, none)

	second := half
	second.texcoord = 1
	expect_cutout(t, 1, second, 255, raster.FULL_REGION, right)

	shifted := half
	shifted.transform = pbr.Uv_Transform {
		offset = {0.5, 0},
		scale  = {1, 1},
	}
	expect_cutout(t, 0, shifted, 255, raster.FULL_REGION, left)

	lower :: proc(x, y: int) -> bool { return x >= SIZE / 2 && y >= SIZE / 2 }
	expect_cutout(t, 0, half, 255, {0, SIZE / 2, SIZE, SIZE}, lower)
}
