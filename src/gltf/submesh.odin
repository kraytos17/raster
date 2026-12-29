package gltf

import "core:encoding/json"
import "core:strings"
import "src:asset"
import "src:logs"
import materials "src:material"
import "src:mesh"
import "src:vmath"

@(private)
extract_variant_names :: proc(state: ^Build_State, out: ^[dynamic]string) -> asset.Error {
	if ext_value, has_ext := state.doc.root["extensions"]; has_ext {
		ext_obj, ext_ok := (ext_value).(json.Object)
		if !ext_ok {
			return asset.fail(.Gltf, .MalformedGltf, "top level \"extensions\" is not an object")
		}
		if pl_value, has_pl := ext_obj["KHR_materials_variants"]; has_pl {
			pl_obj, pl_ok := (pl_value).(json.Object)
			if !pl_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"top level KHR_materials_variants is not an object",
				)
			}
			if variants_value, has_variants := pl_obj["variants"]; has_variants {
				variants_arr, variants_ok := (variants_value).(json.Array)
				if !variants_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"top level KHR_materials_variants: \"variants\" is not an array",
					)
				}
				for entry_value in variants_arr {
					entry, entry_ok := (entry_value).(json.Object)
					if !entry_ok {
						return asset.fail(
							.Gltf,
							.MalformedGltf,
							"material variant %d of %d is not an object",
							len(out),
							len(variants_arr),
						)
					}

					name_value, has_name := entry["name"]
					name_str, name_ok := name_value.(json.String)
					if !has_name || !name_ok {
						return asset.fail(
							.Gltf,
							.MalformedGltf,
							"material variant %d of %d: \"name\" must be a string (present: %v)",
							len(out),
							len(variants_arr),
							has_name,
						)
					}
					append(out, strings.clone(string(name_str), state.doc.allocator))
				}
				logs.debug(.Gltf, "read the names of %d material variants", len(variants_arr))
			}
		}
	}
	return .None
}

variant_material :: proc(
	sub: ^Submesh,
	variant_index: int,
) -> (
	material: ^materials.Loaded,
	ok: bool,
) {
	if variant_index < 0 {
		return &sub.material, true
	}
	if variant_index >= len(sub.variants) || !sub.variants[variant_index].present {
		return nil, false
	}
	return &sub.variants[variant_index].material, true
}

// Whether all triangles face one way, like those of a sheet or a relief. Without back
// faces nothing at all is seen of such a model from behind.
is_one_sided :: proc(submeshes: []Submesh) -> bool {
	mean: vmath.Vec3
	for sub in submeshes {
		if sub.mesh.topology == .Triangles {
			for i := 0; i + 2 < len(sub.mesh.indices); i += 3 {
				mean += facing(sub.mesh, i)
			}
		}
	}
	if mean == {} {
		return false
	}
	for sub in submeshes {
		if sub.mesh.topology == .Triangles {
			for i := 0; i + 2 < len(sub.mesh.indices); i += 3 {
				if vmath.dot(facing(sub.mesh, i), mean) < 0 {
					return false
				}
			}
		}
	}
	return true
}

// The normal of the triangle at index `first`, twice its area long.
@(private = "file")
facing :: proc(shape: mesh.Mesh, first: int) -> vmath.Vec3 {
	corner := shape.positions[shape.indices[first]]
	return vmath.cross(
		shape.positions[shape.indices[first + 1]] - corner,
		shape.positions[shape.indices[first + 2]] - corner,
	)
}

// Draws the back faces of every material too.
show_both_sides :: proc(submeshes: []Submesh) {
	for &sub in submeshes {
		sub.material.factors.double_sided = true
		for &variant in sub.variants {
			variant.material.factors.double_sided = true
		}
	}
}

// The meshes nothing is seen through, in the temporary allocator. None if any part of
// the model moves, as that changes what hides what.
solid_meshes :: proc(submeshes: []Submesh) -> []^mesh.Mesh {
	solid := make([dynamic]^mesh.Mesh, 0, len(submeshes), context.temp_allocator)
	for &sub in submeshes {
		if len(sub.parts) > 0 {
			return nil
		}

		factors := &sub.material.factors
		if sub.mesh.topology == .Triangles &&
		   factors.alpha_mode == .Opaque &&
		   factors.transmission == 0 {
			append(&solid, &sub.mesh)
		}
	}
	return solid[:]
}

// Frees what `load` or `parse` returned. `allocator` must be the one they
// were given.
destroy :: proc(submeshes: ^[dynamic]Submesh, allocator := context.allocator) {
	context.allocator = allocator
	for &sub in submeshes^ {
		mesh.destroy(&sub.mesh)
		materials.destroy(&sub.material)
		for &variant in sub.variants {
			materials.destroy(&variant.material)
		}

		delete(sub.variants)
		delete_soa(sub.bind)
		delete_soa(sub.skin)
		delete_soa(sub.morph)
		for part in sub.parts {
			delete(part.morph_weights_static)
			if part.rig_owned {
				skin_rig_destroy(part.rig)
			}
		}
		delete(sub.parts)
	}
	delete(submeshes^)
}
