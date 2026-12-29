package gltf

import "core:testing"

// Lossless 2x2 WebP: (255,0,0,255) (0,200,10,255) / (30,60,250,128) (90,91,92,255).
@(private = "file")
fx_webp := [?]u8 {
	82,
	73,
	70,
	70,
	62,
	0,
	0,
	0,
	87,
	69,
	66,
	80,
	86,
	80,
	56,
	76,
	49,
	0,
	0,
	0,
	47,
	1,
	64,
	0,
	16,
	31,
	32,
	16,
	32,
	156,
	152,
	20,
	41,
	81,
	64,
	66,
	228,
	136,
	37,
	254,
	223,
	34,
	36,
	32,
	100,
	51,
	253,
	15,
	38,
	8,
	72,
	8,
	207,
	101,
	185,
	96,
	30,
	201,
	179,
	4,
	217,
	0,
	101,
	170,
	48,
	139,
	232,
	127,
	236,
	0,
}

// The textured triangle with its image replaced by a WebP reached through
// EXT_texture_webp; the plain source points at no image.
@(private = "file")
webp_triangle :: proc(image: []byte) -> []byte {
	return triangle_glb(
		{
			root = `,"extensionsRequired":["EXT_texture_webp"]`,
			textures = `[{"source":7,"extensions":{"EXT_texture_webp":{"source":0}}}]`,
			image = image,
		},
	)
}

@(test)
test_webp_texture_loads_and_rejects_truncation :: proc(t: ^testing.T) {
	submeshes, ok := load_ok(t, webp_triangle(fx_webp[:]))
	if !ok {
		return
	}
	defer destroy(&submeshes)

	base := submeshes[0].material.textures[.Base_Color].levels[0]
	testing.expect_value(t, base.width, 2)
	testing.expect_value(t, base.height, 2)
	// Tiled 4x4 storage: the second row starts at offset 4.
	testing.expect_value(t, base.texels[0], 0xFFFF0000)
	testing.expect_value(t, base.texels[1], 0xFF00C80A)
	testing.expect_value(t, base.texels[4], 0x801E3CFA)
	testing.expect_value(t, base.texels[5], 0xFF5A5B5C)

	expect_rejected(t, webp_triangle(fx_webp[:40]), .MalformedImage, "truncated")
}
