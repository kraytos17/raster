package shade

import colors "src:color"
import "src:pbr"
import "src:vmath"

// Writes one shaded pixel to the HDR plane, or encoded to `color` without one.
@(private)
store_pbr_pixel :: #force_inline proc(
	color: []u32,
	hdr: [][3]f32,
	pixel: int,
	mode: pbr.Alpha_Mode,
	shaded: vmath.Vec3,
	a: f32,
) {
	if hdr != nil {
		if mode == .Blend {
			under := hdr[pixel]
			hdr[pixel] = {
				shaded.x * a + under[0] * (1 - a),
				shaded.y * a + under[1] * (1 - a),
				shaded.z * a + under[2] * (1 - a),
			}
		} else {
			hdr[pixel] = {shaded.x, shaded.y, shaded.z}
		}
		return
	}
	if mode == .Blend {
		// Blending needs the unquantized channels.
		sr := colors.from_linear(shaded.x) * 255
		sg := colors.from_linear(shaded.y) * 255
		sb := colors.from_linear(shaded.z) * 255
		dst := color[pixel]
		dr := f32((dst >> 16) & 0xFF)
		dg := f32((dst >> 8) & 0xFF)
		db := f32(dst & 0xFF)
		color[pixel] = colors.pack(
			{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
		)
	} else {
		color[pixel] =
			0xFF000000 |
			colors.encode_byte(shaded.x) << 16 |
			colors.encode_byte(shaded.y) << 8 |
			colors.encode_byte(shaded.z)
	}
}
