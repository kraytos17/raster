package gltf

import "core:encoding/json"
import "core:slice"
import "src:asset"
import "src:logs"
import "src:vmath"

// The nodes array, cached in build_scene; read from the document when unset.
@(private)
state_nodes :: proc(state: ^Build_State) -> (json.Array, asset.Error) {
	if state.nodes != nil {
		return state.nodes, .None
	}
	return array_field(state.doc.root, "nodes")
}

@(private)
visit_node :: proc(
	state: ^Build_State,
	node_index: int,
	parent_world: vmath.Mat4,
	depth: int,
) -> asset.Error {
	if depth > 128 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d is %d levels deep, at most 128 are allowed",
			node_index,
			depth,
		)
	}
	if slice.contains(state.path[:], node_index) {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d is its own ancestor, found again at depth %d",
			node_index,
			depth,
		)
	}
	for node_index >= len(state.visited) {
		append(&state.visited, false)
	}
	if state.visited[node_index] {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d is visited again at depth %d, a node has only one parent",
			node_index,
			depth,
		)
	}

	state.visited[node_index] = true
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
) -> asset.Error {
	nodes, nodes_err := state_nodes(state)
	if nodes_err != .None {
		return nodes_err
	}

	node, node_err := object_at(nodes, node_index)
	if node_err != .None {
		logs.debug(.Gltf, "in node %d", node_index)
		return node_err
	}

	local, matrix_err := node_matrix(node)
	if matrix_err != .None {
		logs.debug(.Gltf, "in node %d", node_index)
		return matrix_err
	}

	world := vmath.mul_mat_mat(parent_world, local)
	if node_index >= 0 && node_index < len(state.node_worlds) {
		state.node_worlds[node_index] = world
	}
	if mesh_value, present := field(node, "mesh"); present && !state.skip_meshes {
		mesh_index, mesh_ok := gltf_int(mesh_value)
		if !mesh_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: mesh %v is not a whole number",
				node_index,
				mesh_value,
			)
		}

		skin_index := -1
		if skin_value, skin_present := field(node, "skin"); skin_present {
			si, si_ok := gltf_int(skin_value)
			if !si_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: skin %v is not a whole number",
					node_index,
					skin_value,
				)
			}
			skin_index = si
		}

		meshes, meshes_err := array_field(state.doc.root, "meshes")
		if meshes_err != .None {
			return meshes_err
		}

		gltf_mesh, mesh_obj_err := object_at(meshes, mesh_index)
		if mesh_obj_err != .None {
			logs.debug(.Gltf, "in node %d, mesh %d", node_index, mesh_index)
			return mesh_obj_err
		}

		morph_weights, has_node_weights, nw_err := weights_field(node)
		if nw_err != .None {
			logs.debug(.Gltf, "in node %d", node_index)
			return nw_err
		}
		if !has_node_weights {
			mesh_weights, _, mw_err := weights_field(gltf_mesh)
			if mw_err != .None {
				logs.debug(.Gltf, "in node %d, mesh %d", node_index, mesh_index)
				return mw_err
			}
			morph_weights = mesh_weights
		}

		primitives, prim_err := array_field(gltf_mesh, "primitives")
		if prim_err != .None {
			logs.debug(.Gltf, "in node %d, mesh %d", node_index, mesh_index)
			return prim_err
		}
		// Targets without default weights start at zero, and still animate.
		if len(morph_weights) == 0 && len(primitives) > 0 {
			if first, is_object := as_object(primitives[0]); is_object {
				if value, has_targets := field(first, "targets"); has_targets {
					if targets, is_array := as_array(value); is_array {
						morph_weights = make([]f32, len(targets), context.temp_allocator)
					} else {
						logs.warn(
							.Gltf,
							"node %d, mesh %d: morph targets is not an array, the mesh will not morph",
							node_index,
							mesh_index,
						)
					}
				}
			}
		}
		for primitive_value, primitive_index in primitives {
			primitive, prim_ok := as_object(primitive_value)
			if !prim_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d, mesh %d: primitive %d is not a JSON object",
					node_index,
					mesh_index,
					primitive_index,
				)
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
				logs.debug(
					.Gltf,
					"in node %d, mesh %d, primitive %d",
					node_index,
					mesh_index,
					primitive_index,
				)
				return prim_err_code
			}
		}
	}
	if children_value, present := field(node, "children"); present {
		children, children_ok := as_array(children_value)
		if !children_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: children is not an array",
				node_index,
			)
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: child %v is not a whole number",
					node_index,
					child_value,
				)
			}

			child_err := visit_node(state, child_index, world, depth + 1)
			if child_err != .None {
				return child_err
			}
		}
	}
	return .None
}
