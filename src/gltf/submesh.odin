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
	if ext_value, has_ext := field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return asset.fail(.Gltf, .MalformedGltf, "top level \"extensions\" is not an object")
		}
		if pl_value, has_pl := field(ext_obj, "KHR_materials_variants"); has_pl {
			pl_obj, pl_ok := as_object(pl_value)
			if !pl_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"top level KHR_materials_variants is not an object",
				)
			}
			if variants_value, has_variants := field(pl_obj, "variants"); has_variants {
				variants_arr, variants_ok := as_array(variants_value)
				if !variants_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"top level KHR_materials_variants: \"variants\" is not an array",
					)
				}
				for entry_value in variants_arr {
					entry, entry_ok := as_object(entry_value)
					if !entry_ok {
						return asset.fail(
							.Gltf,
							.MalformedGltf,
							"material variant %d of %d is not an object",
							len(out),
							len(variants_arr),
						)
					}

					name_value, has_name := field(entry, "name")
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
	if variant_index >= len(sub.variant_present) || !sub.variant_present[variant_index] {
		return nil, false
	}
	return &sub.variant_materials[variant_index], true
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
		for &variant in sub.variant_materials {
			variant.factors.double_sided = true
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
	for i in 0 ..< len(submeshes^) {
		mesh.destroy(&submeshes^[i].mesh)
		materials.destroy(&submeshes^[i].material)
		for &vm in submeshes^[i].variant_materials {
			materials.destroy(&vm)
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
