package tiled

import "core:testing"
import "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:shade"
import "src:texture"
import "src:vmath"

// PBR draws refuse any bound texture that is empty or in the wrong color space;
// diffuse draws only read the base.
@(test)
test_validate_textures_rejects_unusable_textures :: proc(t: ^testing.T) {
	srgb, srgb_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	encoded, encoded_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, srgb_err, texture.Error.None)
	testing.expect_value(t, encoded_err, texture.Error.None)
	defer texture.destroy(&srgb)
	defer texture.destroy(&encoded)
	// Claims the right space but holds nothing.
	empty_srgb := texture.Texture {
		color_space = .Srgb,
	}
	empty_encoded := texture.Texture {
		color_space = .Encoded_Bytes,
	}
	fb, err := framebuffer.init(4, 4)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	textures := Pbr_Scene_Textures {
		slots = #partial {.Base_Color = &srgb},
	}
	slots := [?]struct {
		name: string,
		slot: ^^texture.Texture,
		srgb: bool,
	} {
		{"base", &textures.slots[.Base_Color], true},
		{"emissive", &textures.slots[.Emissive], true},
		{"metallic_roughness", &textures.slots[.Metallic_Roughness], false},
		{"normal_map", &textures.slots[.Normal], false},
		{"occlusion", &textures.slots[.Occlusion], false},
		{"clearcoat", &textures.slots[.Clearcoat], false},
		{"clearcoat_roughness", &textures.slots[.Clearcoat_Roughness], false},
		{"specular", &textures.slots[.Specular], false},
		{"specular_color", &textures.slots[.Specular_Color], true},
		{"sheen_color", &textures.slots[.Sheen_Color], true},
		{"retroreflection", &textures.slots[.Retroreflection], false},
		{"sheen_roughness", &textures.slots[.Sheen_Roughness], false},
		{"anisotropy", &textures.slots[.Anisotropy], false},
		{"iridescence", &textures.slots[.Iridescence], false},
		{"iridescence_thickness", &textures.slots[.Iridescence_Thickness], false},
		{"thickness", &textures.slots[.Thickness], false},
		{"transmission", &textures.background, false},
		{"transmission_factor", &textures.slots[.Transmission], false},
	}
	for s in slots {
		bound := s.slot^
		tries := [?]struct {
			tex: ^texture.Texture,
			ok:  bool,
		} {
			{s.srgb ? &srgb : &encoded, true},
			{s.srgb ? &encoded : &srgb, false},
			{s.srgb ? &empty_srgb : &empty_encoded, false},
		}
		for try, i in tries {
			s.slot^ = try.tex
			ok := validate_textures(&textures, .Pbr)
			testing.expectf(t, ok == try.ok, "%s, case %d: ok = %v", s.name, i, ok)
		}
		s.slot^ = bound
	}

	environment: environments.Ibl
	textures.environment = &environment
	ok := validate_textures(&textures, .Pbr)
	testing.expect(t, !ok, "environment with no maps accepted")
	textures.slots[.Normal] = &srgb
	ok = validate_textures(&textures, .Diffuse)
	testing.expect(t, ok, "diffuse draws ignore the PBR inputs")
}

// A rejected draw leaves the frame as it was.
@(test)
test_rejected_draw_does_not_clear_the_frame :: proc(t: ^testing.T) {
	fb, err := framebuffer.init(4, 4)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	fb.color[5] = 0xFF00FF00
	empty: texture.Texture
	textures := Pbr_Scene_Textures { slots = #partial {.Base_Color = &empty} }
	_, ok := pbr_shader(fb.width, fb.height, &textures, {}, {}, .Pbr)
	testing.expect(t, !ok, "empty base accepted")
	testing.expect_value(t, fb.color[5], u32(0xFF00FF00))
}

// The first directional light becomes the sun; the rest fill the punctual slots,
// no further than there are slots.
@(test)
test_authored_lights_fill_the_sun_and_punctual_slots :: proc(t: ^testing.T) {
	fb, err := framebuffer.init(4, 4)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	lights: [shade.MAX_PUNCTUAL_LIGHTS + 4]gltf.Light
	for &light, i in lights {
		light = {
			kind      = .Point,
			color     = {1, 1, 1},
			intensity = f32(i + 1),
		}
	}
	lights[1] = {
		kind      = .Directional,
		color     = {1, 0.5, 0.25},
		intensity = 8,
		direction = {0, -1, 0},
	}
	lights[2] = {
		kind      = .Directional,
		color     = {1, 1, 1},
		intensity = 99,
		direction = {1, 0, 0},
	}

	textures := Pbr_Scene_Textures {
		lights = lights[:],
	}
	state, ok := pbr_shader(fb.width, fb.height, &textures, {}, camera.Camera{}, .Diffuse)
	testing.expect(t, ok, "state")
	testing.expect_value(t, state.sun_direction, vmath.Vec3{0, 1, 0})
	testing.expect_value(t, state.sun_radiance, vmath.Vec3{8, 4, 2})
	testing.expect_value(t, len(state.punctual), shade.MAX_PUNCTUAL_LIGHTS)
	// The second directional stays a punctual light; the sun is not one twice.
	testing.expect_value(t, state.punctual[0].radiance, vmath.Vec3{1, 1, 1})
	testing.expect_value(t, state.punctual[1].radiance, vmath.Vec3{99, 99, 99})
}
