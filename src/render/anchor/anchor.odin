package anchor

import "src:camera"
import "src:gltf"
import materials "src:material"
import "src:pbr"
import "src:shade"
import "src:texture"
import "src:tiled"
import "src:vmath"

// The camera every pinned profile render uses.
CAMERA :: camera.Camera {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

// One rendered configuration: optional PBR maps plus a diffuse control.
Variant_Id :: enum {
	Direct,
	Metallic_Roughness,
	Normal_Map,
	Diffuse_Ibl,
	Specular_Ibl,
	Full,
	Diffuse,
	Diffuse_Srgb,
	Clearcoat,
	Sheen,
	Punctual,
}

Variant :: struct {
	key:                string,
	name:               string,
	slug:               string,
	base_encoded:       bool,
	use_mr:             bool,
	use_normal:         bool,
	use_env:            bool,
	env_specular_scale: f32,
	shading:            shade.Shading,
	clearcoat:          f32,
	sheen:              vmath.Vec3,
	lights:             []gltf.Light,
}

// A non-empty list needs a directional light, or the sun is off.
@(rodata)
PUNCTUAL_LIGHTS := [4]gltf.Light {
	{kind = .Directional, color = {1, 1, 1}, intensity = 0.6, direction = {0, -0.6, -0.8}},
	{kind = .Point, color = {1, 1, 1}, intensity = 4, range = 10, position = {2, 1, 2}},
	{kind = .Point, color = {1, 1, 1}, intensity = 4, range = 10, position = {-2, 1, 2}},
	{
		kind = .Spot,
		color = {1, 1, 1},
		intensity = 8,
		position = {0, 2, 3},
		direction = {0, -0.5547002, -0.8320503},
		inner_cone = 0.2,
		outer_cone = 0.5,
	},
}

VARIANTS := [Variant_Id]Variant {
	.Direct = {key = "direct", name = "direct only", slug = "direct-only", shading = .Pbr},
	.Metallic_Roughness = {
		key = "mr",
		name = "metallic-roughness only",
		slug = "metallic-roughness-only",
		use_mr = true,
		shading = .Pbr,
	},
	.Normal_Map = {
		key = "normal",
		name = "normal map only",
		slug = "normal-map-only",
		use_normal = true,
		shading = .Pbr,
	},
	.Diffuse_Ibl = {
		key = "diffuse-ibl",
		name = "diffuse IBL only",
		slug = "diffuse-ibl-only",
		use_env = true,
		shading = .Pbr,
	},
	.Specular_Ibl = {
		key = "specular-ibl",
		name = "specular IBL only",
		slug = "specular-ibl-only",
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
	},
	.Full = {
		key = "full",
		name = "full material",
		slug = "full-material",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
	},
	.Diffuse = {
		key = "diffuse",
		name = "diffuse baseline",
		slug = "diffuse-baseline",
		base_encoded = true,
		shading = .Diffuse,
	},
	.Diffuse_Srgb = {
		key = "diffuse-srgb",
		name = "diffuse with sRGB base",
		slug = "diffuse-srgb",
		shading = .Diffuse,
	},
	.Clearcoat = {
		key = "clearcoat",
		name = "clearcoat",
		slug = "clearcoat",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		clearcoat = 1,
	},
	.Sheen = {
		key = "sheen",
		name = "sheen",
		slug = "sheen",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		sheen = {0.8, 0.6, 0.4},
	},
	.Punctual = {
		key = "punctual",
		name = "punctual lights",
		slug = "punctual",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		lights = PUNCTUAL_LIGHTS[:],
	},
}

// The base colour map's mip 0 rearranged to row-major and re-encoded as
// plain bytes: the diffuse control reads it without the sRGB decode.
encoded_base :: proc(loaded: ^materials.Loaded) -> (texture.Texture, texture.Error) {
	level := loaded.textures[.Base_Color].levels[0]
	pixels := make([]u32, level.width * level.height, context.temp_allocator)
	for row in 0 ..< level.height {
		for col in 0 ..< level.width {
			pixels[row * level.width + col] = texture.texel(
				&level,
				texture.layout_index(.Tiled_4x4, level.width, level.height, row, col),
			)
		}
	}
	return texture.init(level.width, level.height, pixels, .Tiled_4x4, .Encoded_Bytes)
}

// The scene textures and material factors one variant renders with.
variant_scene :: proc(
	loaded: ^materials.Loaded,
	encoded: ^texture.Texture,
	id: Variant_Id,
) -> (
	textures: tiled.Pbr_Scene_Textures,
	material: pbr.Material,
) {
	variant := VARIANTS[id]
	base := &loaded.textures[.Base_Color]
	if variant.base_encoded {
		base = encoded
	}
	textures = tiled.Pbr_Scene_Textures {
		slots = #partial{.Base_Color = base},
	}
	if variant.use_mr {
		textures.slots[.Metallic_Roughness] = &loaded.textures[.Metallic_Roughness]
	}
	if variant.use_normal {
		textures.slots[.Normal] = &loaded.textures[.Normal]
	}
	if variant.use_env {
		textures.environment = &loaded.environment
	}
	textures.lights = variant.lights

	material = loaded.factors
	material.env_specular_scale = variant.env_specular_scale
	material.clearcoat = variant.clearcoat
	material.sheen_color_factor = variant.sheen
	return textures, material
}
