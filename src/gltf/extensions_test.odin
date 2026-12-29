package gltf

import "core:testing"
import mats "src:material"
import "src:pbr"
import "src:texture"
import "src:vmath"

@(private = "file")
Slot :: enum {
	Clearcoat,
	Clearcoat_Roughness,
	Specular,
	Specular_Color,
	Sheen_Color,
	Sheen_Roughness,
	Anisotropy,
	Iridescence,
	Iridescence_Thickness,
	Transmission,
	Thickness,
}

@(private = "file")
slots :: proc(m: ^mats.Loaded) -> (set: bit_set[Slot]) {
	if .Clearcoat in m.present {
		set += {.Clearcoat}
	}
	if .Clearcoat_Roughness in m.present {
		set += {.Clearcoat_Roughness}
	}
	if .Specular in m.present {
		set += {.Specular}
	}
	if .Specular_Color in m.present {
		set += {.Specular_Color}
	}
	if .Sheen_Color in m.present {
		set += {.Sheen_Color}
	}
	if .Sheen_Roughness in m.present {
		set += {.Sheen_Roughness}
	}
	if .Anisotropy in m.present {
		set += {.Anisotropy}
	}
	if .Iridescence in m.present {
		set += {.Iridescence}
	}
	if .Iridescence_Thickness in m.present {
		set += {.Iridescence_Thickness}
	}
	if .Transmission in m.present {
		set += {.Transmission}
	}
	if .Thickness in m.present {
		set += {.Thickness}
	}
	return
}

// The textured triangle with material 0 carrying `extensions`, all required.
@(private = "file")
extended_glb :: proc(names, extensions: string, material := "") -> []u8 {
	return triangle_glb(
		{
			root = cat(`,"extensionsRequired":[`, names, `]`),
			material = cat(material, `,"extensions":{`, extensions, `}`),
		},
	)
}

@(test)
test_material_extensions :: proc(t: ^testing.T) {
	Case :: struct {
		names:      string,
		extensions: string,
		material:   string,
		slots:      bit_set[Slot],
		change:     proc(f: ^pbr.Material),
	}
	cases := []Case {
		{
			`"KHR_materials_clearcoat"`,
			`"KHR_materials_clearcoat":{"clearcoatFactor":0.75,"clearcoatRoughnessFactor":0.25,` +
			`"clearcoatTexture":{"index":0},"clearcoatRoughnessTexture":{"index":0}}`,
			"",
			{.Clearcoat, .Clearcoat_Roughness},
			proc(f: ^pbr.Material) {
				f.clearcoat = 0.75
				f.clearcoat_roughness = 0.25
			},
		},
		{
			`"KHR_materials_specular"`,
			`"KHR_materials_specular":{"specularFactor":0.5,` +
			`"specularColorFactor":[0.25,0.5,0.75],"specularTexture":{"index":0},` +
			`"specularColorTexture":{"index":0}}`,
			"",
			{.Specular, .Specular_Color},
			proc(f: ^pbr.Material) {
				f.specular_factor = 0.5
				f.specular_color_factor = {0.25, 0.5, 0.75}
			},
		},
		{
			`"KHR_materials_sheen"`,
			`"KHR_materials_sheen":{"sheenColorFactor":[0.75,0.5,0.25],` +
			`"sheenRoughnessFactor":0.5,` +
			`"sheenColorTexture":{"index":0},"sheenRoughnessTexture":{"index":0}}`,
			"",
			{.Sheen_Color, .Sheen_Roughness},
			proc(f: ^pbr.Material) {
				f.sheen_color_factor = {0.75, 0.5, 0.25}
				f.sheen_roughness_factor = 0.5
			},
		},
		{
			`"KHR_materials_ior","KHR_materials_emissive_strength"`,
			`"KHR_materials_ior":{"ior":2},` +
			`"KHR_materials_emissive_strength":{"emissiveStrength":4}`,
			`,"emissiveFactor":[0.5,0.25,1]`,
			{},
			proc(f: ^pbr.Material) {
				f.ior = 2
				f.emissive = {2, 1, 4}
			},
		},
		{
			`"KHR_materials_unlit"`,
			`"KHR_materials_unlit":{}`,
			"",
			{},
			proc(f: ^pbr.Material) { f.unlit = true },
		},
		{
			`"KHR_materials_transmission","KHR_materials_volume"`,
			`"KHR_materials_transmission":{"transmissionFactor":0.8,` +
			`"transmissionTexture":{"index":0}},"KHR_materials_volume":` +
			`{"attenuationColor":[0.5,0.25,0.125],"attenuationDistance":0.5,` +
			`"thicknessFactor":0.75,"thicknessTexture":{"index":0}}`,
			"",
			{.Transmission, .Thickness},
			proc(f: ^pbr.Material) {
				f.transmission = 0.8
				f.attenuation_color = {0.5, 0.25, 0.125}
				f.attenuation_distance = 0.5
				f.thickness = 0.75
			},
		},
		{
			`"KHR_materials_iridescence"`,
			`"KHR_materials_iridescence":{"iridescenceFactor":0.75,"iridescenceIor":1.6,` +
			`"iridescenceThicknessMinimum":200,"iridescenceThicknessMaximum":600,` +
			`"iridescenceTexture":{"index":0},"iridescenceThicknessTexture":{"index":0}}`,
			"",
			{.Iridescence, .Iridescence_Thickness},
			proc(f: ^pbr.Material) {
				f.iridescence = 0.75
				f.iridescence_ior = 1.6
				f.iridescence_thickness_minimum = 200
				f.iridescence_thickness_maximum = 600
			},
		},
		{
			`"KHR_materials_anisotropy"`,
			`"KHR_materials_anisotropy":{"anisotropyStrength":0.5,"anisotropyRotation":1.25,` +
			`"anisotropyTexture":{"index":0}}`,
			"",
			{.Anisotropy},
			proc(f: ^pbr.Material) {
				f.anisotropy = 0.5
				f.anisotropy_rotation = 1.25
			},
		},
	}

	plain, ok := load_ok(t, triangle_glb())
	if !ok {
		return
	}
	defer destroy(&plain)

	for c in cases {
		submeshes := load_ok(t, extended_glb(c.names, c.extensions, c.material)) or_continue
		defer destroy(&submeshes)
		got := submeshes[0].material.factors
		want := plain[0].material.factors
		c.change(&want)
		// Values derived from the authored ones are not part of the file.
		want.iridescence_thickness = got.iridescence_thickness
		want.anisotropy_direction = got.anisotropy_direction
		testing.expectf(t, got == want, "%s: %v", c.names, got)
		testing.expect_value(t, slots(&submeshes[0].material), c.slots)
	}
}

// The reflectance stops at 1, not the colour that scales it.
@(test)
test_specular_colour_above_one_is_kept :: proc(t: ^testing.T) {
	submeshes, ok := load_ok(
		t,
		extended_glb(
			`"KHR_materials_specular","KHR_materials_retroreflection"`,
			`"KHR_materials_specular":{"specularColorFactor":[4,0.5,-1]},` +
			`"KHR_materials_retroreflection":{"retroreflectionFactor":0.75,` +
			`"retroreflectionTexture":{"index":0}}`,
		),
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	m := &submeshes[0].material
	testing.expect_value(t, m.factors.specular_color_factor, vmath.Vec3{4, 0.5, 0})
	testing.expect_value(t, m.factors.retroreflection, f32(0.75))
	testing.expect(t, .Retroreflection in m.present)
	testing.expect_value(
		t,
		m.textures[.Retroreflection].color_space,
		texture.Color_Space.Encoded_Bytes,
	)
}

// Colours are authored in sRGB, strengths and roughness as they are, even where one image
// serves both.
@(test)
test_extension_colour_textures_are_srgb :: proc(t: ^testing.T) {
	submeshes, ok := load_ok(
		t,
		extended_glb(
			`"KHR_materials_specular","KHR_materials_sheen"`,
			`"KHR_materials_specular":{"specularTexture":{"index":0},` +
			`"specularColorTexture":{"index":0}},"KHR_materials_sheen":` +
			`{"sheenColorTexture":{"index":0},"sheenRoughnessTexture":{"index":0}}`,
		),
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	m := &submeshes[0].material
	testing.expect_value(t, m.textures[.Specular_Color].color_space, texture.Color_Space.Srgb)
	testing.expect_value(t, m.textures[.Sheen_Color].color_space, texture.Color_Space.Srgb)
	testing.expect_value(t, m.textures[.Specular].color_space, texture.Color_Space.Encoded_Bytes)
	testing.expect_value(
		t,
		m.textures[.Sheen_Roughness].color_space,
		texture.Color_Space.Encoded_Bytes,
	)
}

@(test)
test_rejects_out_of_range_extension_values :: proc(t: ^testing.T) {
	cases := []string {
		`"KHR_materials_ior":{"ior":0.5}`,
		`"KHR_materials_volume":{"attenuationDistance":0}`,
		`"KHR_materials_volume":{"thicknessFactor":-1}`,
		`"KHR_materials_iridescence":{"iridescenceFactor":1,"iridescenceIor":0.5}`,
	}
	for c in cases {
		expect_rejected(t, extended_glb("", c), .MalformedGltf, c)
	}
}

@(test)
test_sampler_settings :: proc(t: ^testing.T) {
	sampled :: proc(sampler: string) -> []u8 {
		return triangle_glb(
			{textures = cat(`[{"source":0,"sampler":0}],"samplers":[{`, sampler, `}]`)},
		)
	}
	Settings :: struct {
		wrap_s, wrap_t: texture.Wrap,
		mag:            texture.Filter,
		min:            texture.Min_Filter,
		anisotropy:     f32,
	}
	defaults := Settings{.Repeat, .Repeat, .Linear, .Linear_Mipmap_Linear, 1}
	Case :: struct {
		sampler: string,
		want:    Settings,
	}
	cases := []Case {
		{``, defaults},
		{
			`"wrapS":33071,"wrapT":33648`,
			{.Clamp_To_Edge, .Mirrored_Repeat, .Linear, .Linear_Mipmap_Linear, 1},
		},
		{
			`"magFilter":9728,"minFilter":9984`,
			{.Repeat, .Repeat, .Nearest, .Nearest_Mipmap_Nearest, 1},
		},
		{`"minFilter":9985`, {.Repeat, .Repeat, .Linear, .Linear_Mipmap_Nearest, 1}},
		{`"minFilter":9986`, {.Repeat, .Repeat, .Linear, .Nearest_Mipmap_Linear, 1}},
		{`"anisotropy":8`, {.Repeat, .Repeat, .Linear, .Linear_Mipmap_Linear, 8}},
		{`"anisotropy":99`, {.Repeat, .Repeat, .Linear, .Linear_Mipmap_Linear, 16}},
		{`"anisotropy":0`, defaults},
	}
	for c in cases {
		submeshes := load_ok(t, sampled(c.sampler)) or_continue
		defer destroy(&submeshes)
		tex := &submeshes[0].material.textures[.Base_Color]
		got := Settings{tex.wrap_s, tex.wrap_t, tex.mag_filter, tex.min_filter, tex.anisotropy}
		testing.expectf(t, got == c.want, "{%s}: %v", c.sampler, got)
	}

	for bad in ([]string{`"wrapS":9999`, `"magFilter":9999`, `"minFilter":9999`}) {
		expect_rejected(t, sampled(bad), .MalformedGltf, bad)
	}
	missing := triangle_glb({textures = `[{"source":0,"sampler":5}]`})
	expect_rejected(t, missing, .MalformedGltf, "sampler out of range")
}

// A directional, a point and a spot light on nodes 1 to 3; node 4 is a child of
// the first that is rotated to look along +X.
@(private = "file")
LIGHTS_EXTRA ::
	`,"extensionsRequired":["KHR_lights_punctual"],` +
	`"extensions":{"KHR_lights_punctual":{"lights":[` +
	`{"type":"directional","color":[1,0.5,0.25],"intensity":2,"range":9},` +
	`{"type":"point","color":[0,1,0],"intensity":3,"range":7},` +
	`{"type":"spot","intensity":4,"spot":{"innerConeAngle":0.25,"outerConeAngle":1.0}}]}}`

@(private = "file")
lights_json :: proc(f: ^Fixture) -> string {
	light :: `{"extensions":{"KHR_lights_punctual":{"light":`
	return scene_json(
		f,
		`{"mesh":0},` +
		light +
		`0}},"translation":[1,2,3],"children":[4]},` +
		light +
		`1}},"translation":[0,5,0]},` +
		light +
		`2}}},` +
		light +
		`0}},"rotation":[0,-0.7071068,0,0.7071068],"translation":[0,0,1]}`,
		MESH,
		LIGHTS_EXTRA,
		"0,1,2,3",
	)
}

@(test)
test_punctual_lights :: proc(t: ^testing.T) {
	f := triangle_geometry()
	json_text := lights_json(&f)

	lights: [dynamic]Light
	defer delete(lights)
	submeshes, err := parse(build_glb(json_text, f.bin[:]), ".", lights = &lights)
	testing.expect_value(t, err, nil)
	defer destroy(&submeshes)
	if !testing.expect_value(t, len(lights), 4) {
		return
	}
	// Depth first: the first light, its child, then the other roots.
	testing.expect_value(t, lights[0].kind, pbr.Light_Kind.Directional)
	testing.expect_value(t, lights[0].color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, lights[0].intensity, 2)
	testing.expect_value(t, lights[0].range, 0)
	testing.expect_value(t, lights[0].position, vmath.Vec3{1, 2, 3})
	testing.expect_value(t, lights[0].direction, vmath.Vec3{0, 0, -1})
	testing.expect_value(t, lights[1].position, vmath.Vec3{1, 2, 4})
	expect_near(t, lights[1].direction, {1, 0, 0})
	testing.expect_value(t, lights[2].kind, pbr.Light_Kind.Point)
	testing.expect_value(t, lights[2].position, vmath.Vec3{0, 5, 0})
	testing.expect_value(t, lights[2].range, 7)
	testing.expect_value(t, lights[3].kind, pbr.Light_Kind.Spot)
	testing.expect_value(t, lights[3].inner_cone, 0.25)
	testing.expect_value(t, lights[3].outer_cone, 1)

	// A spot with only an outer angle narrower than 45 degrees allows as an inner angle, and
	// one with no angles at all.
	Spot :: struct {
		spot:         string,
		inner, outer: f32,
	}
	for c in ([]Spot{{`{"outerConeAngle":0.5}`, 0, 0.5}, {`{}`, 0, 0.7853982}}) {
		clear(&lights)
		text := replaced(json_text, `{"innerConeAngle":0.25,"outerConeAngle":1.0}`, c.spot)
		spot, spot_err := parse(build_glb(text, f.bin[:]), ".", lights = &lights)
		if testing.expectf(t, spot_err == .None, "%s: %v", c.spot, spot_err) {
			testing.expect_value(t, lights[3].inner_cone, c.inner)
			testing.expect_value(t, lights[3].outer_cone, c.outer)
			destroy(&spot)
		}
	}

	Case :: struct {
		old, new: string,
	}
	bad := []Case {
		{`"type":"directional"`, `"type":"laser"`},
		{`"light":0`, `"light":9`},
		{`"intensity":2`, `"intensity":-1`},
		{`"range":7`, `"range":-1`},
		{`"innerConeAngle":0.25`, `"innerConeAngle":1.25`},
		{`"outerConeAngle":1.0`, `"outerConeAngle":2.0`},
		{`"innerConeAngle":0.25`, `"innerConeAngle":-0.25`},
	}
	for c in bad {
		clear(&lights)
		edited := build_glb(replaced(json_text, c.old, c.new), f.bin[:])
		rejected, bad_err := parse(edited, ".", lights = &lights)
		testing.expectf(t, bad_err == .MalformedGltf, "%s: %v", c.new, bad_err)
		if bad_err == .None {
			destroy(&rejected)
		}
	}
}

@(private = "file")
camera_glb :: proc(camera: string) -> []u8 {
	f := triangle_geometry()
	return scene_glb(
		&f,
		`{"mesh":0},{"translation":[1,0,0],"children":[2]},{"camera":0,"translation":[0,0,5]}`,
		MESH,
		cat(`,"cameras":[`, camera, `]`),
		"0,1",
	)
}

@(test)
test_authored_camera :: proc(t: ^testing.T) {
	PERSPECTIVE :: `{"type":"perspective","perspective":{"yfov":0.5,"znear":0.1,"zfar":50}}`
	cam: Authored_Camera
	submeshes, err := parse(camera_glb(PERSPECTIVE), ".", authored_camera = &cam)
	testing.expect_value(t, err, nil)
	defer destroy(&submeshes)
	testing.expect_value(t, cam, Authored_Camera{{1, 0, 5}, {0, 0, -1}, 0.5, 0.1, 50})

	// Orthographic cameras are not used.
	unused: Authored_Camera
	ortho := camera_glb(
		`{"type":"orthographic","orthographic":{"xmag":1,"ymag":1,"znear":0.1,"zfar":50}}`,
	)
	ortho_submeshes, ortho_err := parse(ortho, ".", authored_camera = &unused)
	testing.expect_value(t, ortho_err, nil)
	defer destroy(&ortho_submeshes)
	testing.expect_value(t, unused, Authored_Camera{})

	bad := []string {
		`{"type":"fisheye"}`,
		`{"type":"perspective"}`,
		`{"type":"perspective","perspective":{"yfov":0,"znear":0.1}}`,
		`{"type":"perspective","perspective":{"yfov":1,"znear":-1}}`,
	}
	for c in bad {
		rejected, bad_err := parse(camera_glb(c), ".", authored_camera = &unused)
		testing.expectf(t, bad_err == .MalformedGltf, "%s: %v", c, bad_err)
		if bad_err == .None {
			destroy(&rejected)
		}
	}
}

@(test)
test_material_variants :: proc(t: ^testing.T) {
	variants :: proc(second_variant: string) -> []u8 {
		f := triangle_geometry()
		mapped := cat(
			`{`,
			ATTRIBUTES,
			`,"material":0,"extensions":{"KHR_materials_variants":{"mappings":[`,
			`{"material":1,"variants":[0]},{"material":2,"variants":[`,
			second_variant,
			`]}]}}}`,
		)
		return scene_glb(
			&f,
			`{"mesh":0}`,
			cat(`{"primitives":[`, mapped, `,{`, ATTRIBUTES, `,"material":0}]}`),
			`,"materials":[{},{"pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}},` +
			`{"pbrMetallicRoughness":{"baseColorFactor":[0,1,0,1]}}],` +
			`"extensions":{"KHR_materials_variants":{"variants":[{"name":"A"},{"name":"B"}]}},` +
			`"extensionsRequired":["KHR_materials_variants"]`,
		)
	}

	names: [dynamic]string
	defer {
		for name in names {
			delete(name)
		}
		delete(names)
	}
	submeshes, err := parse(variants("1"), ".", variant_names = &names)
	testing.expect_value(t, err, nil)
	defer destroy(&submeshes)
	if !testing.expect_value(t, len(submeshes), 2) || !testing.expect_value(t, len(names), 2) {
		return
	}
	testing.expect_value(t, names[0], "A")
	testing.expect_value(t, names[1], "B")

	mapped, plain := &submeshes[0], &submeshes[1]
	if len(mapped.variant_present) == 0 || !mapped.variant_present[0] {
		mapped, plain = plain, mapped
	}
	default_material, default_ok := variant_material(mapped, -1)
	testing.expect(t, default_ok && default_material == &mapped.material)
	for want, variant in ([]vmath.Vec3{{1, 0, 0}, {0, 1, 0}}) {
		material, present := variant_material(mapped, variant)
		if testing.expectf(t, present, "variant %d", variant) {
			testing.expect_value(t, material.factors.base_color, want)
		}
	}
	// A primitive without a mapping is not drawn in a variant.
	_, plain_present := variant_material(plain, 0)
	testing.expect(t, !plain_present)

	expect_rejected(t, variants("0"), .MalformedGltf, "one variant mapped twice")
	expect_rejected(t, variants(""), .MalformedGltf, "a mapping without variants")
	expect_rejected(t, variants("2"), .MalformedGltf, "a variant that does not exist")
}

// Thickness is measured in mesh units, so it grows with the node that places the
// mesh: each size gets its own submesh, and turning one does not.
@(test)
test_volume_thickness_follows_the_node_scale :: proc(t: ^testing.T) {
	f := triangle_geometry()
	glb := scene_glb(
		&f,
		`{"mesh":0,"scale":[2,2,2]},{"mesh":0,"scale":[2,2,2],"rotation":[0,0.6,0,0.8]},` +
		`{"mesh":0,"scale":[3,3,3]}`,
		cat(`{"primitives":[{`, ATTRIBUTES, `,"material":0}]}`),
		`,"materials":[{"extensions":{"KHR_materials_volume":{"thicknessFactor":0.5}}}]`,
		"0,1,2",
	)
	submeshes, err := parse(glb, ".")
	defer destroy(&submeshes)
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(submeshes), 2) {
		return
	}
	for want, i in ([]f32{1, 1.5}) {
		got := submeshes[i].material.factors.thickness
		testing.expectf(t, abs(got - want) < 0.001, "submesh %d: thickness %v", i, got)
	}
	testing.expect_value(t, len(submeshes[0].mesh.positions), 6)
}
