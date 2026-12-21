package gltf

import "src:assets"
import "src:vmath"

@(private)
visit_node :: proc(
	state: ^Build_State,
	node_index: int,
	parent_world: vmath.Mat4,
	depth: int,
) -> assets.Asset_Error {
	if depth > 128 {
		return .MalformedGltf
	}
	for ancestor in state.path {
		if ancestor == node_index {
			return .MalformedGltf
		}
	}

	append(&state.path, node_index)
	defer pop(&state.path)
	return visit_node_inner(state, node_index, parent_world, depth)
}

@(private = "file")
visit_node_inner :: proc(
	state: ^Build_State,
	node_index: int,
	parent_world: vmath.Mat4,
	depth: int,
) -> assets.Asset_Error {
	if depth > 128 {
		return .MalformedGltf
	}

	nodes, nodes_err := array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}

	node, node_err := object_at(nodes, node_index)
	if node_err != .None {
		return node_err
	}

	local, matrix_err := node_matrix(node)
	if matrix_err != .None {
		return matrix_err
	}

	world := vmath.mul_mat_mat(parent_world, local)
	if node_index >= 0 && node_index < len(state.node_worlds) {
		state.node_worlds[node_index] = world
	}
	if mesh_value, present := field(node, "mesh"); present && !state.skip_meshes {
		mesh_index, mesh_ok := gltf_int(mesh_value)
		if !mesh_ok {
			return .MalformedGltf
		}

		skin_index := -1
		if skin_value, skin_present := field(node, "skin"); skin_present {
			si, si_ok := gltf_int(skin_value)
			if !si_ok {
				return .MalformedGltf
			}
			skin_index = si
		}

		meshes, meshes_err := array_field(state.doc.root, "meshes")
		if meshes_err != .None {
			return meshes_err
		}

		gltf_mesh, mesh_obj_err := object_at(meshes, mesh_index)
		if mesh_obj_err != .None {
			return mesh_obj_err
		}

		morph_weights, has_node_weights, nw_err := weights_field(node)
		if nw_err != .None {
			return nw_err
		}
		if !has_node_weights {
			mesh_weights, _, mw_err := weights_field(gltf_mesh)
			if mw_err != .None {
				return mw_err
			}
			morph_weights = mesh_weights
		}

		primitives, prim_err := array_field(gltf_mesh, "primitives")
		if prim_err != .None {
			return prim_err
		}
		for primitive_value in primitives {
			primitive, prim_ok := as_object(primitive_value)
			if !prim_ok {
				return .MalformedGltf
			}

			prim_err_code := append_primitive(
				state,
				primitive,
				world,
				skin_index,
				node_index,
				morph_weights,
			)
			if prim_err_code != .None {
				return prim_err_code
			}
		}
	}
	if children_value, present := field(node, "children"); present {
		children, children_ok := as_array(children_value)
		if !children_ok {
			return .MalformedGltf
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return .MalformedGltf
			}

			child_err := visit_node(state, child_index, world, depth + 1)
			if child_err != .None {
				return child_err
			}
		}
	}
	return .None
}

@(private = "file")
Normal_Accum :: struct {
	mesh:        ^assets.Mesh,
	accumulated: []vmath.Vec3,
}

@(private = "file")
accumulate_face_normal :: proc(ctx: ^Normal_Accum, i0, i1, i2: u32) {
	mesh := ctx.mesh
	face := vmath.cross(
		mesh.positions[i1] - mesh.positions[i0],
		mesh.positions[i2] - mesh.positions[i0],
	)

	ctx.accumulated[i0] = ctx.accumulated[i0] + face
	ctx.accumulated[i1] = ctx.accumulated[i1] + face
	ctx.accumulated[i2] = ctx.accumulated[i2] + face
}

@(private)
fill_missing_normals :: proc(state: ^Build_State) {
	mesh := &state.mesh
	accumulated := make([]vmath.Vec3, len(mesh.positions), context.temp_allocator)
	accum := Normal_Accum {
		mesh        = mesh,
		accumulated = accumulated,
	}

	assets.for_each_triangle(Normal_Accum, mesh.indices[:], &accum, accumulate_face_normal)
	for range_pair in state.needs_normals {
		for vertex in range_pair[0] ..< range_pair[1] {
			if vmath.length_squared(accumulated[vertex]) == 0 {
				mesh.normals[vertex] = {0, 0, 1}
			} else {
				mesh.normals[vertex] = vmath.normalize(accumulated[vertex])
			}
		}
	}
}
