package gltf

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is

import "base:runtime"
import "core:encoding/json"
import "src:asset"
import "src:logs"

@(private)
emit_primitive_indices :: proc(
	state: ^Build_State,
	doc: ^Doc,
	primitive: json.Object,
	prim_mode: Primitive_Mode,
	vertex_count: int,
	base: int,
	allocator: runtime.Allocator,
) -> (
	index_start: int,
	err: asset.Error,
) {
	index_start = len(state.mesh.indices)
	seq: []u32
	seq_vals: []u32
	if indices_value, has_indices := field(primitive, "indices"); has_indices {
		indices_index, indices_ok := gltf_int(indices_value)
		if !indices_ok {
			return 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"primitive \"indices\" is %v, must be the whole number of an accessor",
				indices_value,
			)
		}

		vals, indices_err := accessor_indices(doc, indices_index, allocator)
		if indices_err != .None {
			logs.debug(.Gltf, "in the primitive indices, accessor %d", indices_index)
			return 0, indices_err
		}

		seq_vals = vals
		seq = seq_vals
	} else if prim_mode != .Triangles {
		seq = make([]u32, vertex_count, context.temp_allocator)
		for i in 0 ..< vertex_count {
			seq[i] = u32(i)
		}
	}
	defer if seq_vals != nil { delete(seq_vals, allocator) }
	for index in seq {
		if int(index) >= vertex_count {
			return 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"primitive index %d must be below its vertex count %d",
				index,
				vertex_count,
			)
		}
	}
	index_count := len(seq) if seq != nil else vertex_count
	incomplete: bool
	switch prim_mode {
	case .Lines:
		incomplete = index_count % 2 != 0
	case .Line_Loop, .Line_Strip:
		incomplete = index_count < 2
	case .Triangles:
		incomplete = index_count % 3 != 0
	case .Triangle_Strip, .Triangle_Fan:
		incomplete = index_count < 3
	case .Points:
	}
	if incomplete {
		logs.warn(
			.Gltf,
			"primitive mode %d has %d indices, which leaves an incomplete point, line or triangle",
			int(prim_mode),
			index_count,
		)
	}
	switch prim_mode {
	case .Points:
		for index in seq {
			vertex := u32(base) + index
			append(&state.mesh.indices, vertex, vertex, vertex)
		}
	case .Lines, .Line_Loop, .Line_Strip:
		// Pairs for LINES, consecutive vertices for strips and loops.
		step := 2 if prim_mode == .Lines else 1
		for i := 0; i + 1 < len(seq); i += step {
			end := u32(base) + seq[i + 1]
			append(&state.mesh.indices, u32(base) + seq[i], end, end)
		}
		if prim_mode == .Line_Loop && len(seq) >= 2 {
			first := u32(base) + seq[0]
			append(&state.mesh.indices, u32(base) + seq[len(seq) - 1], first, first)
		}
	case .Triangles:
		// Indices left over would shift the triangles of every primitive after this one.
		whole := index_count - index_count % 3
		if seq != nil {
			for index in seq[:whole] {
				append(&state.mesh.indices, u32(base) + index)
			}
		} else {
			for vertex in 0 ..< whole {
				append(&state.mesh.indices, u32(base + vertex))
			}
		}
	case .Triangle_Strip:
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
	case .Triangle_Fan:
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
