package document

import "core:encoding/json"
import "core:slice"

Accessor_Info :: struct {
	buffer_index:   int,
	offset:         int,
	stride:         int,
	component_type: int,
	component_size: int,
	components:     int,
	count:          int,
	normalized:     bool,
}

// Extensions this loader supports; a document may require or use any of them.
Extension :: enum u8 {
	Clearcoat,
	Texture_Transform,
	Specular,
	Retroreflection,
	Unlit,
	Sheen,
	Anisotropy,
	Iridescence,
	Transmission,
	Volume,
	Lights_Punctual,
	Materials_Variants,
	Ior,
	Emissive_Strength,
	Mesh_Quantization,
	Meshopt,
	Texture_WebP,
	Draco,
	Texture_Basisu,
	// Who made the file and under what licence: nothing to draw.
	Xmp,
	Xmp_Json_Ld,
}

@(rodata)
EXTENSION_NAMES := [Extension]string {
	.Clearcoat          = "KHR_materials_clearcoat",
	.Texture_Transform  = "KHR_texture_transform",
	.Specular           = "KHR_materials_specular",
	.Retroreflection    = "KHR_materials_retroreflection",
	.Unlit              = "KHR_materials_unlit",
	.Sheen              = "KHR_materials_sheen",
	.Anisotropy         = "KHR_materials_anisotropy",
	.Iridescence        = "KHR_materials_iridescence",
	.Transmission       = "KHR_materials_transmission",
	.Volume             = "KHR_materials_volume",
	.Lights_Punctual    = "KHR_lights_punctual",
	.Materials_Variants = "KHR_materials_variants",
	.Ior                = "KHR_materials_ior",
	.Emissive_Strength  = "KHR_materials_emissive_strength",
	.Mesh_Quantization  = "KHR_mesh_quantization",
	.Meshopt            = "EXT_meshopt_compression",
	.Texture_WebP       = "EXT_texture_webp",
	.Draco              = "KHR_draco_mesh_compression",
	.Texture_Basisu     = "KHR_texture_basisu",
	.Xmp                = "KHR_xmp",
	.Xmp_Json_Ld        = "KHR_xmp_json_ld",
}

extension_from_name :: proc(name: string) -> (Extension, bool) {
	index, found := name_value(slice.enumerated_array(&EXTENSION_NAMES), name)
	return Extension(index), found
}

// Extensions the document declares in extensionsUsed or -Required.
declared_extensions :: proc(root: json.Object) -> bit_set[Extension;u32] {
	declared: bit_set[Extension;u32]
	for key in ([2]string{"extensionsUsed", "extensionsRequired"}) {
		value := root[key] or_continue
		list := (value).(json.Array) or_continue
		for entry in list {
			if text, is_string := entry.(json.String); is_string {
				if ext, known := extension_from_name(string(text)); known {
					declared += {ext}
				}
			}
		}
	}
	return declared
}
