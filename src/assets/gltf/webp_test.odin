package gltf

import "core:strings"
import "core:testing"
import "src:assets"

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
	bin := triangle_bin(image)
	defer delete(bin)
	text := triangle_json(len(bin), len(image), "", "")
	text, _ = strings.replace(
		text,
		`"textures":[{"source":0}]`,
		`"textures":[{"source":7,"extensions":{"EXT_texture_webp":{"source":0}}}]`,
		1,
		context.temp_allocator,
	)
	text, _ = strings.replace(
		text,
		`"scene":0,`,
		`"scene":0,"extensionsRequired":["EXT_texture_webp"],`,
		1,
		context.temp_allocator,
	)
	return build_glb(text, bin)
}

@(test)
test_webp_texture_loads :: proc(t: ^testing.T) {
	glb := webp_triangle(fx_webp[:])
	defer delete(glb)
	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	if err != .None {
		return
	}
	defer destroy_submeshes(&submeshes)

	base := submeshes[0].material.base_color_texture.levels[0]
	testing.expect_value(t, base.width, 2)
	testing.expect_value(t, base.height, 2)
	// Tiled 4x4 storage: the second row starts at offset 4.
	testing.expect_value(t, base.texels[0], 0xFFFF0000)
	testing.expect_value(t, base.texels[1], 0xFF00C80A)
	testing.expect_value(t, base.texels[4], 0x801E3CFA)
	testing.expect_value(t, base.texels[5], 0xFF5A5B5C)

	cut := webp_triangle(fx_webp[:40])
	defer delete(cut)
	_, cut_err := parse_bytes(cut, ".")
	testing.expect_value(t, cut_err, assets.Asset_Error.MalformedImage)
}
