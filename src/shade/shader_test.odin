package shade

import "core:simd"
import "core:testing"
import "src:raster"
import shadows "src:shadow"
import "src:texture"
import "src:vmath"

@(test)
test_diffuse_quad_lighting_matches_hand_arithmetic :: proc(t: ^testing.T) {
	// One-texel texture of mid gray; normal along +Z, sun from (0,3,4)/5 so
	// n.l = 0.8. Gain = 0.4 + 0.8 * 0.6 = 0.88 (no shadow map: always lit).
	texels := []u32{0xFF808080}
	tex, tex_err := texture.init(1, 1, texels)
	testing.expect_value(t, tex_err, texture.Error.None)
	defer texture.destroy(&tex)

	shader := Shader {
		textures      = #partial {.Base_Color = &tex},
		sun_direction = vmath.normalize(vmath.Vec3{0, 3, 4}),
		ambient       = SCENE_AMBIENT,
		sun_scale     = SCENE_SUN_SCALE,
	}

	color := make([]u32, 2 * 2)
	defer delete(color)
	samples := Quad_Samples {
		normal = {0, 0, 1},
		color  = {1, 1, 1, 1},
	}

	quads := []Shading_Quad{{samples = &samples, visible = 0xF}}
	store_diffuse_quads(color, nil, 2, &shader, quads)
	// 128/255 * 0.88 = 0.44172 -> *255 = 112.64 -> rounds to 113 (0x71).
	for pixel in color {
		testing.expect_value(t, pixel, u32(0xFF717171))
	}
}

@(test)
test_shadow_lookup_detects_occluder :: proc(t: ^testing.T) {
	shadow := shadows.init()
	defer shadows.destroy(&shadow)

	shader := Shader {
		shadow      = &shadow,
		shadow_bias = shadows.BIAS,
	}
	// Light clip (0, 0, 0.5, 1) maps to the map center.
	light_clip := vmath.Vec4{0, 0, 0.5, 1}

	lit :: proc(shader: ^Shader, light: vmath.Vec4) -> bool {
		lanes := [4]simd.f32x4{light.x, light.y, light.z, light.w}
		depth_map, _ := shader.shadow.(^shadows.Map)
		return simd.reduce_and(shadow_lit_lanes(depth_map, shader, lanes, simd.f32x4(1))) != 0
	}

	// Empty map (all 0): the point is in front of every occluder, lit.
	testing.expect(t, lit(&shader, light_clip), "empty map is lit")

	// Occluder at depth 1 covers the center: 0.5 + bias < 1, shadowed.
	for &value in shadow.depth {
		value = 1
	}
	testing.expect(t, !lit(&shader, light_clip), "occluder shadows the point")

	// No shadow map at all: always lit.
	shader.shadow = nil
	testing.expect(t, lit(&shader, light_clip), "no map is lit")
}

@(test)
test_quad_samples_hold_each_attribute_in_its_field :: proc(t: ^testing.T) {
	// Attribute i is i, 10i and 100i at the corners, except a constant red.
	vertices: [3]raster.Clip_Vertex
	for i in 0 ..< QUAD_SAMPLE_COUNT {
		vertices[0].attrs[i] = f32(i)
		vertices[1].attrs[i] = f32(i) * 10
		vertices[2].attrs[i] = f32(i) * 100
	}
	for &vertex in vertices {
		vertex.attrs[ATTR_COLOR] = 0.1
	}
	// Each lane weights the corners differently; the last one sums to 0.75.
	weights := [3]simd.f32x4{{1, 0, 0, 0.25}, {0, 1, 0, 0.25}, {0, 0, 1, 0.25}}
	scale := simd.f32x4{1, 10, 100, 27.75}

	samples: Quad_Samples
	interpolate_quad(&samples, &vertices, weights)
	fields := [?]struct {
		first:  int,
		values: []simd.f32x4,
	} {
		{ATTR_UV, samples.uv[:]},
		{ATTR_NORMAL, samples.normal[:]},
		{ATTR_POSITION, samples.position[:]},
		{ATTR_LIGHT, samples.light[:]},
		{ATTR_TANGENT, samples.tangent[:]},
		{ATTR_COLOR, samples.color[:]},
		{ATTR_UV1, samples.uv1[:]},
	}
	for field in fields {
		for value, i in field.values {
			attribute := field.first + i
			expected := simd.f32x4(f32(attribute)) * scale
			if attribute == ATTR_COLOR {
				expected = simd.f32x4(0.1) // exactly, whatever the weights
			}
			testing.expect_value(t, value, expected)
		}
	}
}
