package render

import "core:testing"
import "src:memory"
import "src:raster"
import "src:vmath"

@(test)
test_diffuse_quad_lighting_matches_hand_arithmetic :: proc(t: ^testing.T) {
	// One-texel texture of mid gray; normal along +Z, sun from (0,3,4)/5 so
	// n.l = 0.8. Gain = 0.4 + 0.8 * 0.6 = 0.88 (no shadow map: always lit).
	texels := []u32{0xFF808080}
	tex, tex_err := memory.texture_init(1, 1, texels)
	testing.expect_value(t, tex_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&tex)

	shader := Floor_Shader {
		texture       = &tex,
		sun_direction = vmath.normalize(vmath.Vec3f{0, 3, 4}),
		ambient       = SCENE_AMBIENT,
		sun_scale     = SCENE_SUN_SCALE,
	}

	color := make([]u32, 2 * 2)
	defer delete(color)
	quad := raster.Quad_Barycentrics {
		visible_mask  = 0xF,
		coverage_mask = 0xF,
	}
	samples: [4]Diffuse_Sample
	for lane in 0 ..< 4 {
		samples[lane].uv = {0, 0}
		samples[lane].normal = {0, 0, 1}
		samples[lane].color = {1, 1, 1, 1}
	}

	store_diffuse_quad(color, nil, 2, &shader, &quad, 0, 0, &samples, 0)
	// 128/255 * 0.88 = 0.44172 -> *255 = 112.64 -> rounds to 113 (0x71).
	for pixel in color {
		testing.expect_value(t, pixel, u32(0xFF717171))
	}
}

@(test)
test_shadow_lookup_detects_occluder :: proc(t: ^testing.T) {
	shadow := shadow_map_init()
	defer shadow_map_destroy(&shadow)

	shader := Floor_Shader {
		shadow_map  = &shadow,
		shadow_bias = SHADOW_BIAS,
	}
	// Light clip (0, 0, 0.5, 1) maps to the map center.
	light_clip := vmath.Vec4f{0, 0, 0.5, 1}

	// Empty map (all 0): the point is in front of every occluder, lit.
	testing.expect(t, shadow_lit_dot(&shader, light_clip, 1), "empty map is lit")

	// Occluder at depth 1 covers the center: 0.5 + bias < 1, shadowed.
	for &value in shadow.depth {
		value = 1
	}
	testing.expect(t, !shadow_lit_dot(&shader, light_clip, 1), "occluder shadows the point")

	// No shadow map at all: always lit.
	shader.shadow_map = nil
	testing.expect(t, shadow_lit_dot(&shader, light_clip, 1), "no map is lit")
}
