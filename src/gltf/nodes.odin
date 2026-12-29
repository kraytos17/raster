package gltf

import "core:slice"
import "src:asset"
import "src:logs"
import geo "src:mesh"
import "src:vmath"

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
	if depth > 128 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d is %d levels deep, at most 128 are allowed",
			node_index,
			depth,
		)
	}

	nodes, nodes_err := array_field(state.doc.root, "nodes")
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

@(private = "file")
Normal_Accum :: struct {
	mesh:        ^geo.Mesh,
	accumulated: []vmath.Vec3, // of the vertices from `first` on
	first:       int,
}

@(private = "file")
accumulate_face_normal :: proc(ctx: ^Normal_Accum, i0, i1, i2: u32) {
	mesh := ctx.mesh
	face := vmath.cross(
		mesh.positions[i1] - mesh.positions[i0],
		mesh.positions[i2] - mesh.positions[i0],
	)
	for index in ([3]u32{i0, i1, i2}) {
		ctx.accumulated[int(index) - ctx.first] += face
	}
}

@(private = "file")
normal_from_faces :: proc(sum: vmath.Vec3) -> vmath.Vec3 {
	if vmath.length_squared(sum) == 0 {
		return {0, 0, 1}
	}
	return vmath.normalize(sum)
}

// Smooth normals for a vertex range from the triangles in `indices`, which
// refer to that range only.
@(private)
recompute_normals :: proc(mesh: ^geo.Mesh, indices: []u32, first, count: int) {
	accum := Normal_Accum {
		mesh        = mesh,
		accumulated = make([]vmath.Vec3, count, context.temp_allocator),
		first       = first,
	}

	geo.for_each_triangle(Normal_Accum, indices, &accum, accumulate_face_normal)
	for sum, i in accum.accumulated {
		mesh.normals[first + i] = normal_from_faces(sum)
	}
}

@(private)
fill_missing_normals :: proc(state: ^Build_State) {
	mesh := &state.mesh
	accumulated := make([]vmath.Vec3, len(mesh.positions), context.temp_allocator)
	accum := Normal_Accum {
		mesh        = mesh,
		accumulated = accumulated,
	}

	geo.for_each_triangle(Normal_Accum, mesh.indices[:], &accum, accumulate_face_normal)
	for range_pair in state.needs_normals {
		for vertex in range_pair[0] ..< range_pair[1] {
			mesh.normals[vertex] = normal_from_faces(accumulated[vertex])
		}
	}
}
