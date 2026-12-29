package shade

import "core:simd"
import colors "src:color"
import "src:shadow"
import "src:texture"
import "src:wide"

// Textured diffuse store for one or two quads of a draw: samples the base
// texture, lights it with the sun and shadow visibility, then writes the visible
// lanes. Lanes 0 to 3 are the first quad, 4 to 7 the second.
@(private)
store_diffuse_quads :: proc(
	color: []u32,
	hdr: [][3]f32,
	width: int,
	shader: ^Shader,
	quads: []Shading_Quad,
) {
	material := &shader.material
	base := &shader.textures[.Base_Color].levels[0]
	bytes: [2][4]simd.f32x4
	visible: u32
	for quad, i in quads {
		set := 1 if material.texcoords[.Base_Color] == 1 else 0
		uv := quad.samples.uv1 if set == 1 else quad.samples.uv
		u, v := simd.to_array(uv.x), simd.to_array(uv.y)

		apply_uv_transform(&u, &v, material.transforms[.Base_Color])
		lods: [4]f32
		if quad.mixed == nil {
			derivatives := transform_derivatives(
				quad.derivatives[set],
				material.transforms[.Base_Color],
			)
			lods = texture.mip_lod(derivatives, base.width, base.height)
		} else {
			room: texture.Lane_Derivatives = ---
			mixed := transform_mixed(&quad.mixed[set], material.transforms[.Base_Color], &room)
			for &lod, lane in lods {
				lod = texture.mip_lod(mixed.sets[mixed.of[lane]], base.width, base.height)
			}
		}

		bytes[i] = texture.sample_trilinear_bytes4_lods(shader.textures[.Base_Color], u, v, lods)
		visible |= quad.visible << uint(4 * i)
	}

	// A single quad fills both halves; the second has no visible lanes.
	first, second := quads[0].samples, quads[len(quads) - 1].samples
	texel := join4(bytes[0], bytes[1])
	normal := join3(first.normal, second.normal)
	light := join4(first.light, second.light)
	vertex_color := join4(first.color, second.color)
	normal.x, normal.y, normal.z = wide.normalize(normal.x, normal.y, normal.z)
	sun := shader.sun_direction
	ndotl :=
		normal.x * simd.f32x8(sun.x) + normal.y * simd.f32x8(sun.y) + normal.z * simd.f32x8(sun.z)

	sunlight := simd.f32x8(shader.sun_scale)
	switch source in shader.shadow {
	case ^shadow.Soft:
		sunlight *= simd.from_array(
			shadow.soft_visibility_lanes(source, light, normal, sun, visible),
		)
	case ^shadow.Map:
		sunlight = simd.select(shadow_lit_lanes(source, shader, light, ndotl), sunlight, simd.f32x8(0))
	case nil:
	}

	full := simd.f32x8(255)
	lit: Vec8x3
	lit.r, lit.g, lit.b = wide.apply_light_dot(
		texel[2] / full,
		texel[1] / full,
		texel[0] / full,
		ndotl,
		shader.ambient,
		sunlight,
	)

	lit.r *= vertex_color.r
	lit.g *= vertex_color.g
	lit.b *= vertex_color.b
	if hdr != nil && material.alpha_mode == .Opaque && visible == 0xFF {
		store_hdr_quads8(hdr, width, quads, lit)
		return
	}

	alphas := simd.to_array(texel[3] / full * simd.f32x8(material.alpha))
	red, green, blue := simd.to_array(lit.r), simd.to_array(lit.g), simd.to_array(lit.b)
	pixels: [8]u32
	if hdr == nil {
		pixels = wide.quantize_pack(lit.r, lit.g, lit.b)
	}
	for quad, i in quads {
		for corner in 0 ..< 4 {
			lane := 4 * i + corner
			a := alphas[lane]
			if visible & (1 << uint(lane)) == 0 ||
			   material.alpha_mode == .Mask && a < material.alpha_cutoff {
				continue
			}

			pixel := (quad.y + (corner >> 1)) * width + quad.x + (corner & 1)
			if quad.depth != nil {
				quad.depth[pixel] = quad.z[corner]
			}

			blend := material.alpha_mode == .Blend
			if hdr != nil {
				shaded := [3]f32{red[lane], green[lane], blue[lane]}
				under := &hdr[pixel]
				under^ = shaded * a + under^ * (1 - a) if blend else shaded
			} else if blend {
				src, dst := pixels[lane], color[pixel]
				sr := f32((src >> 16) & 0xFF)
				sg := f32((src >> 8) & 0xFF)
				sb := f32(src & 0xFF)
				dr := f32((dst >> 16) & 0xFF)
				dg := f32((dst >> 8) & 0xFF)
				db := f32(dst & 0xFF)
				color[pixel] = colors.pack(
					{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
				)
			} else {
				color[pixel] = pixels[lane]
			}
		}
	}
}
