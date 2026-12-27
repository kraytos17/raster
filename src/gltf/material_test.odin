package gltf

import "core:fmt"
import "core:slice"
import "core:testing"
import "src:asset"
import "src:images"
import mats "src:material"
import "src:pbr"
import "src:vmath"

@(private = "file")
Slot :: enum {
	Base,
	Metallic_Roughness,
	Normal,
	Emissive,
	Occlusion,
}

@(private = "file")
slots :: proc(m: ^mats.Loaded) -> (set: bit_set[Slot]) {
	if m.has_base_color_texture {
		set += {.Base}
	}
	if m.has_metallic_roughness_texture {
		set += {.Metallic_Roughness}
	}
	if m.has_normal_map_texture {
		set += {.Normal}
	}
	if m.has_emissive_texture {
		set += {.Emissive}
	}
	if m.has_occlusion_texture {
		set += {.Occlusion}
	}
	return
}

@(test)
test_core_material_properties :: proc(t: ^testing.T) {
	Case :: struct {
		material: string,
		slots:    bit_set[Slot],
		change:   proc(f: ^pbr.Material),
	}
	unchanged :: proc(f: ^pbr.Material) {  }
	cases := []Case {
		{
			`,"emissiveFactor":[0.5,0.25,0.125]`,
			{.Base},
			proc(f: ^pbr.Material) { f.emissive = {0.5, 0.25, 0.125} },
		},
		{
			`,"emissiveFactor":[0.5,0.25,0.125],"emissiveTexture":{"index":0}`,
			{.Base, .Emissive},
			proc(f: ^pbr.Material) { f.emissive = {0.5, 0.25, 0.125} },
		},
		// normalTexture sits on the material, not in pbrMetallicRoughness.
		{`,"normalTexture":{"index":0}`, {.Base, .Normal}, unchanged},
		{
			`,"occlusionTexture":{"index":0,"strength":0.5}`,
			{.Base, .Occlusion},
			proc(f: ^pbr.Material) { f.occlusion_strength = 0.5 },
		},
		// The default strength is 1.
		{
			`,"occlusionTexture":{"index":0}`,
			{.Base, .Occlusion},
			proc(f: ^pbr.Material) { f.occlusion_strength = 1 },
		},
		{`,"doubleSided":true`, {.Base}, proc(f: ^pbr.Material) { f.double_sided = true }},
		{`,"alphaMode":"MASK","alphaCutoff":0.25`, {.Base}, proc(f: ^pbr.Material) {
				f.alpha_mode = .Mask
				f.alpha_cutoff = 0.25
			}},
		{`,"alphaMode":"BLEND"`, {.Base}, proc(f: ^pbr.Material) { f.alpha_mode = .Blend }},
	}

	plain, ok := load_ok(t, triangle_glb())
	if !ok {
		return
	}
	defer destroy(&plain)
	base := plain[0].material.factors
	testing.expect_value(t, base.alpha_mode, pbr.Alpha_Mode.Opaque)
	testing.expect_value(t, base.double_sided, false)

	for c in cases {
		submeshes := load_ok(t, triangle_glb({material = c.material})) or_continue
		defer destroy(&submeshes)
		want := base
		c.change(&want)
		got := submeshes[0].material.factors
		testing.expectf(t, got == want, "%s: %v", c.material, got)
		testing.expect_value(t, slots(&submeshes[0].material), c.slots)
	}
}

@(test)
test_metallic_roughness_texture_and_alpha_factor :: proc(t: ^testing.T) {
	glb := triangle_glb(
		{
			base_color = `[1,0.5,0.25,0.75]`,
			texture_info = `},"metallicRoughnessTexture":{"index":0`,
		},
	)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	want := bit_set[Slot]{.Base, .Metallic_Roughness}
	testing.expect_value(t, slots(&submeshes[0].material), want)
	testing.expect_value(t, submeshes[0].material.factors.alpha, 0.75)
}

@(test)
test_rejects_malformed_materials :: proc(t: ^testing.T) {
	cases := []string {
		`,"emissiveFactor":[0.5,0.25,0.125,1]`,
		`,"occlusionTexture":5`,
		`,"doubleSided":5`,
		`,"alphaMode":"WATER"`,
		`,"normalTexture":{"index":1}`,
	}
	for c in cases {
		expect_rejected(t, triangle_glb({material = c}), .MalformedGltf, c)
	}
}

// COLOR_0 per primitive, surviving the split into one submesh per material.
@(test)
test_vertex_colors :: proc(t: ^testing.T) {
	f := triangle_geometry()
	rgb := add_accessor(&f, []f32{1, 0, 0, 0, 1, 0, 0, 0, 1}, "VEC3")
	rgba := add_accessor(&f, []f32{1, 0, 0, 0.5, 0, 1, 0, 0.25, 0, 0, 1, 0.75}, "VEC4")
	primitives := fmt.tprintf(
		`{{"primitives":[` +
		`{{"attributes":{{"POSITION":0,"COLOR_0":%d}},"material":0}},` +
		`{{"attributes":{{"POSITION":0,"COLOR_0":%d}},"material":1}},` +
		`{{"attributes":{{"POSITION":0}},"material":2}}]}}`,
		rgb,
		rgba,
	)
	glb := scene_glb(&f, `{"mesh":0}`, primitives, `,"materials":[{},{},{}]`)
	submeshes, ok := load_ok(t, glb, 3)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	want := [3][3]vmath.Vec4 {
		{{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}},
		{{1, 0, 0, 0.5}, {0, 1, 0, 0.25}, {0, 0, 1, 0.75}},
		{{1, 1, 1, 1}, {1, 1, 1, 1}, {1, 1, 1, 1}},
	}
	for &colors, i in want {
		got := submeshes[i].mesh.colors[:]
		testing.expectf(t, slice.equal(got, colors[:]), "submesh %d: %v", i, got)
	}
}

@(test)
test_vertex_color_count_mismatch_rejected :: proc(t: ^testing.T) {
	f := triangle_geometry()
	colors := add_accessor(&f, []f32{1, 0, 0, 0, 1, 0}, "VEC3")
	primitive := fmt.tprintf(
		`{{"primitives":[{{"attributes":{{"POSITION":0,"COLOR_0":%d}}}}]}}`,
		colors,
	)
	glb := scene_glb(&f, `{"mesh":0}`, primitive)
	expect_rejected(t, glb, .MalformedGltf, "two colors for three vertices")
}

// The 8-bit RGB(A) paths convert four pixels at a time; every width from 1 to
// 9 exercises the vector body and the scalar tail of each layout.
@(test)
test_image_pixels_convert_to_argb :: proc(t: ^testing.T) {
	for channels in 1 ..= 4 {
		for depth in ([]int{8, 16}) {
			for width in 1 ..= 9 {
				size := depth / 8
				pixels := make([]byte, width * channels * size, context.temp_allocator)
				for &b, i in pixels {
					b = byte(i * 7 + 3)
				}
				got, err := images.pixels_to_u32(
					pixels,
					width,
					1,
					channels,
					depth,
					context.temp_allocator,
				)
				testing.expect_value(t, err, asset.Error.None)
				for pixel, x in got {
					// 16-bit samples keep their high (second) byte.
					sample: [4]u32
					for c in 0 ..< channels {
						sample[c] = u32(pixels[(x * channels + c) * size + size - 1])
					}
					r, g, b, a := sample[0], sample[0], sample[0], u32(255)
					if channels == 2 {
						a = sample[1]
					} else if channels >= 3 {
						g, b = sample[1], sample[2]
						if channels == 4 {
							a = sample[3]
						}
					}
					want := a << 24 | r << 16 | g << 8 | b
					testing.expectf(
						t,
						pixel == want,
						"%d channels, depth %d, width %d, pixel %d: %08x != %08x",
						channels,
						depth,
						width,
						x,
						pixel,
						want,
					)
				}
			}
		}
	}
}

@(test)
test_image_pixels_bad_format_rejected :: proc(t: ^testing.T) {
	Case :: struct {
		width, height, channels, depth, length: int,
	}
	cases := []Case {
		{1, 1, 5, 8, 5},
		{1, 1, 0, 8, 0},
		{1, 1, 4, 4, 2},
		{0, 1, 4, 8, 0},
		{1, -1, 4, 8, 4},
		{2, 1, 4, 8, 4},
		{1, 1, 3, 8, 4},
	}
	for c in cases {
		pixels := make([]byte, c.length, context.temp_allocator)
		result, err := images.pixels_to_u32(pixels, c.width, c.height, c.channels, c.depth)
		testing.expectf(t, err == .UnsupportedGltf, "%v: %v", c, err)
		testing.expectf(t, result == nil, "%v returned pixels", c)
	}
}

// One image holding both maps is loaded once; a different sampler, or a missing
// metallic-roughness map, needs a texture of its own.
@(test)
test_occlusion_packed_with_metallic_roughness_is_loaded_once :: proc(t: ^testing.T) {
	Case :: struct {
		texture: int,
		packed:  bool,
	}
	for c in ([]Case{{0, true}, {1, true}, {2, false}}) {
		glb := triangle_glb(
			{
				texture_info = `},"metallicRoughnessTexture":{"index":0`,
				material = fmt.tprintf(
					`,"occlusionTexture":{{"index":%d,"texCoord":1,"strength":0.5}}`,
					c.texture,
				),
				textures = `[{"source":0},{"source":0},{"source":0,"sampler":0}]`,
				root = `,"samplers":[{"wrapS":33071}]`,
			},
		)
		submeshes := load_ok(t, glb) or_continue
		defer destroy(&submeshes)
		material := &submeshes[0].material
		testing.expect_value(t, material.occlusion_in_metallic_roughness, c.packed)
		testing.expect_value(t, material.has_occlusion_texture, !c.packed)
		testing.expect(t, material.has_metallic_roughness_texture, "metallic-roughness map")
		testing.expect_value(t, material.factors.occlusion_texcoord, 1)
		testing.expect_value(t, material.factors.occlusion_strength, 0.5)
	}
}
