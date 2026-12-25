package gltf

import json "core:encoding/json"
import "core:strings"
import "src:assets"

@(private)
extract_variant_names :: proc(state: ^Build_State, out: ^[dynamic]string) -> assets.Asset_Error {
	if ext_value, has_ext := field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return .MalformedGltf
		}
		if pl_value, has_pl := field(ext_obj, "KHR_materials_variants"); has_pl {
			pl_obj, pl_ok := as_object(pl_value)
			if !pl_ok {
				return .MalformedGltf
			}
			if variants_value, has_variants := field(pl_obj, "variants"); has_variants {
				variants_arr, variants_ok := as_array(variants_value)
				if !variants_ok {
					return .MalformedGltf
				}
				for entry_value in variants_arr {
					entry, entry_ok := as_object(entry_value)
					if !entry_ok {
						return .MalformedGltf
					}

					name_value, has_name := field(entry, "name")
					name_str, name_ok := name_value.(json.String)
					if !has_name || !name_ok {
						return .MalformedGltf
					}
					append(out, strings.clone(string(name_str), state.doc.allocator))
				}
			}
		}
	}
	return .None
}

submesh_variant_material :: proc(
	sub: ^Submesh,
	variant_index: int,
) -> (
	material: ^assets.Loaded_Pbr_Material,
	ok: bool,
) {
	if variant_index < 0 {
		return &sub.material, true
	}
	if variant_index >= len(sub.variant_present) || !sub.variant_present[variant_index] {
		return nil, false
	}
	return &sub.variant_materials[variant_index], true
}

// Frees what `load` or `parse_bytes` returned. `allocator` must be the one they
// were given.
destroy_submeshes :: proc(submeshes: ^[dynamic]Submesh, allocator := context.allocator) {
	context.allocator = allocator
	for i in 0 ..< len(submeshes^) {
		assets.mesh_destroy(&submeshes^[i].mesh)
		assets.loaded_pbr_material_destroy(&submeshes^[i].material)
		for &vm in submeshes^[i].variant_materials {
			assets.loaded_pbr_material_destroy(&vm)
		}

		delete(submeshes^[i].variant_materials)
		delete(submeshes^[i].variant_present)
		delete(submeshes^[i].bind_positions)
		delete(submeshes^[i].bind_normals)
		delete(submeshes^[i].bind_tangents)
		delete(submeshes^[i].bind_joints)
		delete(submeshes^[i].bind_weights)
		delete(submeshes^[i].morph_positions)
		delete(submeshes^[i].morph_normals)
		delete(submeshes^[i].morph_tangents)
		delete(submeshes^[i].bind_uvs)
		delete(submeshes^[i].bind_uv1s)
		delete(submeshes^[i].bind_colors)
		delete(submeshes^[i].morph_uvs)
		delete(submeshes^[i].morph_uv1s)
		delete(submeshes^[i].morph_colors)
		for part in submeshes^[i].parts {
			delete(part.morph_weights_static)
			if part.rig_owned {
				skin_rig_destroy(part.rig)
			}
		}
		delete(submeshes^[i].parts)
	}
	delete(submeshes^)
}
