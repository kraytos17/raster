package gltf

import json "core:encoding/json"
import "src:assets"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + Loaded_Pbr_Material types. Anything outside the subset is

@(private)
gltf_emit_primitive_indices :: proc(
	state: ^Build_State,
	doc: ^Doc,
	primitive: json.Object,
	prim_mode: int,
	vertex_count: int,
	base: int,
) -> (
	index_start: int,
	err: assets.Asset_Error,
) {
	index_start = len(state.mesh.indices)
	seq: []u32
	seq_vals: []u32
	if indices_value, has_indices := gltf_field(primitive, "indices"); has_indices {
		indices_index, indices_ok := gltf_int(indices_value)
		if !indices_ok {
			return 0, .MalformedGltf
		}

		vals, indices_err := gltf_accessor_indices(doc, indices_index)
		if indices_err != .None {
			return 0, indices_err
		}

		seq_vals = vals
		seq = seq_vals
	} else if prim_mode != 4 {
		seq = make([]u32, vertex_count, context.temp_allocator)
		for i in 0 ..< vertex_count {
			seq[i] = u32(i)
		}
	}
	defer if seq_vals != nil { delete(seq_vals, doc.allocator) }
	for index in seq {
		if int(index) >= vertex_count {
			return 0, .MalformedGltf
		}
	}
	switch prim_mode {
	case 4:
		if seq != nil {
			for index in seq {
				append(&state.mesh.indices, u32(base) + index)
			}
		} else {
			for vertex in 0 ..< vertex_count {
				append(&state.mesh.indices, u32(base + vertex))
			}
		}
	case 5:
		// TRIANGLE_STRIP: alternate winding for odd triangles
		for i in 0 ..< max(0, len(seq) - 2) {
			if i % 2 == 0 {
				append(
					&state.mesh.indices,
					u32(base) + seq[i],
					u32(base) + seq[i + 1],
					u32(base) + seq[i + 2],
				)
			} else {
				append(
					&state.mesh.indices,
					u32(base) + seq[i + 1],
					u32(base) + seq[i],
					u32(base) + seq[i + 2],
				)
			}
		}
	case 6:
		// TRIANGLE_FAN
		for i in 1 ..< max(1, len(seq) - 1) {
			append(
				&state.mesh.indices,
				u32(base) + seq[0],
				u32(base) + seq[i],
				u32(base) + seq[i + 1],
			)
		}
	}
	return index_start, .None
}
