package gltf

import "core:encoding/json"
import cm "core:math"
import "src:asset"
import "src:logs"
import materials "src:material"
import meshes "src:mesh"
import "src:vmath"

@(private)
weights_field :: proc(obj: json.Object) -> (values: []f32, present: bool, err: asset.Error) {
	value, has := field(obj, "weights")
	if !has {
		return nil, false, .None
	}

	arr, ok := as_array(value)
	if !ok {
		return nil, true, asset.fail(
			.Gltf,
			.MalformedGltf,
			"morph \"weights\" of a node or mesh is not an array of numbers",
		)
	}

	values = make([]f32, len(arr), context.temp_allocator)
	for i in 0 ..< len(arr) {
		number, num_ok := float(arr[i])
		if !num_ok {
			return nil, true, asset.fail(
				.Gltf,
				.MalformedGltf,
				"morph weight %d of %d is %v, must be a number",
				i,
				len(arr),
				arr[i],
			)
		}
		values[i] = f32(number)
	}
	return values, true, .None
}

@(private)
number_array :: proc(
	obj: json.Object,
	key: string,
	expected: int,
	fallback: []f64,
) -> (
	values: []f64,
	err: asset.Error,
) {
	// Values are returned in a temp-allocator slice owned by the caller frame;
	// all callers are within one parse_gltf_bytes call.
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	arr, ok := as_array(value)
	if !ok || len(arr) != expected {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"%q must be an array of %d numbers (is an array: %v, entries: %d)",
			key,
			expected,
			ok,
			len(arr),
		)
	}

	values = make([]f64, expected, context.temp_allocator)
	for index in 0 ..< expected {
		number, num_ok := float(arr[index])
		if !num_ok {
			return nil, asset.fail(
				.Gltf,
				.MalformedGltf,
				"%q: entry %d is %v, must be a number",
				key,
				index,
				arr[index],
			)
		}
		values[index] = number
	}
	return values, .None
}

@(private = "file")
quat_matrix :: proc(x, y, z, w: f32) -> vmath.Mat4 {
	length_squared := x * x + y * y + z * z + w * w
	if length_squared == 0 {
		return vmath.identity()
	}

	inv := 1 / cm.sqrt(length_squared)
	nx, ny, nz, nw := x * inv, y * inv, z * inv, w * inv
	xx, yy, zz := nx * nx, ny * ny, nz * nz
	xy, xz, yz := nx * ny, nx * nz, ny * nz
	xw, yw, zw := nx * nw, ny * nw, nz * nw
	// Column-major: m[col] holds the image of basis vector col.
	return vmath.Mat4 {
		{1 - 2 * (yy + zz), 2 * (xy + zw), 2 * (xz - yw), 0},
		{2 * (xy - zw), 1 - 2 * (xx + zz), 2 * (yz + xw), 0},
		{2 * (xz + yw), 2 * (yz - xw), 1 - 2 * (xx + yy), 0},
		{0, 0, 0, 1},
	}
}

@(private)
node_matrix :: proc(node: json.Object) -> (vmath.Mat4, asset.Error) {
	if matrix_value, present := field(node, "matrix"); present {
		arr, ok := as_array(matrix_value)
		if !ok || len(arr) != 16 {
			return {}, asset.fail(.Gltf, .MalformedGltf, "node \"matrix\" must be an array of 16 numbers (is an array: %v, entries: %d)", ok, len(arr))
		}

		result: vmath.Mat4
		for column in 0 ..< 4 {
			for row in 0 ..< 4 {
				number, num_ok := float(arr[column * 4 + row])
				if !num_ok {
					return {}, asset.fail(.Gltf, .MalformedGltf, "node \"matrix\": entry %d is %v, must be a number", column * 4 + row, arr[column * 4 + row])
				}
				result[column][row] = f32(number)
			}
		}
		return result, .None
	}

	translation, t_err := number_array(node, "translation", 3, {0, 0, 0})
	if t_err != .None {
		return {}, t_err
	}

	rotation, r_err := number_array(node, "rotation", 4, {0, 0, 0, 1})
	if r_err != .None {
		return {}, r_err
	}
	if rotation[0] == 0 && rotation[1] == 0 && rotation[2] == 0 && rotation[3] == 0 {
		logs.debug(.Gltf, "node \"rotation\" is all zeros, using no rotation")
	}

	scale, s_err := number_array(node, "scale", 3, {1, 1, 1})
	if s_err != .None {
		return {}, s_err
	}
	return trs_matrix(
			{f32(translation[0]), f32(translation[1]), f32(translation[2])},
			{f32(rotation[0]), f32(rotation[1]), f32(rotation[2]), f32(rotation[3])},
			{f32(scale[0]), f32(scale[1]), f32(scale[2])},
		),
		.None
}

trs_matrix :: proc(t: vmath.Vec3, q: vmath.Vec4, s: vmath.Vec3) -> vmath.Mat4 {
	scale_mat := vmath.Mat4{{s.x, 0, 0, 0}, {0, s.y, 0, 0}, {0, 0, s.z, 0}, {0, 0, 0, 1}}
	return vmath.mul_mat_mat(
		vmath.translation4f(t),
		vmath.mul_mat_mat(quat_matrix(q.x, q.y, q.z, q.w), scale_mat),
	)
}

// Inverse-transpose of the upper 3x3, returned as rows, plus determinant.
@(private)
normal_matrix :: proc(world: vmath.Mat4) -> (rows: [3]vmath.Vec3, determinant: f32) {
	a00 := vmath.at(world, 0, 0)
	a01 := vmath.at(world, 0, 1)
	a02 := vmath.at(world, 0, 2)
	a10 := vmath.at(world, 1, 0)
	a11 := vmath.at(world, 1, 1)
	a12 := vmath.at(world, 1, 2)
	a20 := vmath.at(world, 2, 0)
	a21 := vmath.at(world, 2, 1)
	a22 := vmath.at(world, 2, 2)

	// Cofactor matrix scaled by 1/determinant is the inverse-transpose.
	c00 := a11 * a22 - a12 * a21
	c01 := -(a10 * a22 - a12 * a20)
	c02 := a10 * a21 - a11 * a20
	c10 := -(a01 * a22 - a02 * a21)
	c11 := a00 * a22 - a02 * a20
	c12 := -(a00 * a21 - a01 * a20)
	c20 := a01 * a12 - a02 * a11
	c21 := -(a00 * a12 - a02 * a10)
	c22 := a00 * a11 - a01 * a10
	determinant = a00 * c00 + a01 * c01 + a02 * c02
	if determinant != 0 {
		inv := 1 / determinant
		c00 *= inv; c01 *= inv; c02 *= inv
		c10 *= inv; c11 *= inv; c12 *= inv
		c20 *= inv; c21 *= inv; c22 *= inv
	}

	rows = {{c00, c01, c02}, {c10, c11, c12}, {c20, c21, c22}}
	return rows, determinant
}

// Reverses which side of the triangles is the front. A transform that mirrors does
// the same to what it moves.
@(private)
turn_round :: proc(indices: []u32) {
	for i := 0; i + 2 < len(indices); i += 3 {
		indices[i + 1], indices[i + 2] = indices[i + 2], indices[i + 1]
	}
}

// A vertex range of a submesh that animation rewrites.
Anim_Part :: struct {
	first_vertex, vertex_count: int,
	first_index, index_count:   int, // in the submesh's indices
	rig:                        ^Skin_Rig,
	rig_owned:                  bool,
	node:                       int, // node rig only: the node whose world transform applies
	mirrored:                   bool, // node rig only: its triangles are turned round for that
	normals_valid:              bool, // the primitive authored normals
	tangents_valid:             bool,
	morph_node:                 int,
	morph_start, morph_count:   int, // block of morph_count * vertex_count in morph_*
	morph_weights_static:       []f32, // owned
	morph_normals_valid:        bool,
	morph_tangents_valid:       bool,
	morph_uvs_valid:            bool,
	morph_uv1s_valid:           bool,
	morph_colors_valid:         bool,
}

Submesh :: struct {
	parts:             [dynamic]Anim_Part,
	mesh:              meshes.Mesh,
	material:          materials.Loaded,
	variant_materials: [dynamic]materials.Loaded,
	variant_present:   []bool,
	bind_positions:    [dynamic]vmath.Vec3,
	bind_normals:      [dynamic]vmath.Vec3,
	bind_tangents:     [dynamic]vmath.Vec4,
	bind_joints:       [dynamic]u32,
	bind_weights:      [dynamic]f32,
	morph_positions:   [dynamic]vmath.Vec3,
	morph_normals:     [dynamic]vmath.Vec3,
	morph_tangents:    [dynamic]vmath.Vec3,
	bind_uvs:          [dynamic]vmath.Vec2,
	bind_uv1s:         [dynamic]vmath.Vec2,
	bind_colors:       [dynamic]vmath.Vec4,
	morph_uvs:         [dynamic]vmath.Vec2,
	morph_uv1s:        [dynamic]vmath.Vec2,
	morph_colors:      [dynamic]vmath.Vec4,
}

Authored_Camera :: struct {
	position: vmath.Vec3,
	forward:  vmath.Vec3,
	fov_y:    f32,
	near:     f32,
	far:      f32,
}

Light_Kind :: enum u8 {
	Directional,
	Point,
	Spot,
}

Light :: struct {
	kind:       Light_Kind,
	color:      vmath.Vec3,
	intensity:  f32,
	range:      f32,
	position:   vmath.Vec3,
	direction:  vmath.Vec3,
	inner_cone: f32,
	outer_cone: f32,
	// Of a directional light: radians from its middle to its edge, 0 for the usual.
	size:       f32,
	// The surroundings already hold its reflection, so it only lights diffusely.
	reflected:  bool,
}

@(private)
Prim_Record :: struct {
	vert_start, vert_count:   int,
	index_start, index_count: int,
	material_index:           int,
	skin_index:               int,
	skinned:                  bool,
	has_normals:              bool,
	has_tangents:             bool,
	node_index:               int,
	mirrored:                 bool, // by the node's transform; its triangles are turned round
	node_scale:               f32, // of the node's transform; 1 for a skin
	morph_count:              int,
	morph_start:              int,
	morph_weights:            []f32,
	morph_normals_complete:   bool,
	morph_tangents_complete:  bool,
	morph_uvs_complete:       bool,
	morph_uv1s_complete:      bool,
	morph_colors_complete:    bool,
	variant_materials:        []int,
	topology:                 meshes.Topology,
}

Build_State :: struct {
	doc:                 ^Doc,
	mesh:                meshes.Mesh,
	records:             [dynamic]Prim_Record,
	needs_normals:       [dynamic][2]int,
	path:                [dynamic]int,
	visited:             [dynamic]bool, // every node already walked, by index
	node_worlds:         [dynamic]vmath.Mat4,
	skip_meshes:         bool,
	bind_positions:      [dynamic]vmath.Vec3,
	bind_normals:        [dynamic]vmath.Vec3,
	bind_tangents:       [dynamic]vmath.Vec4,
	bind_joints:         [dynamic]u32,
	bind_weights:        [dynamic]f32,
	morph_pos_deltas:    [dynamic]vmath.Vec3,
	morph_norm_deltas:   [dynamic]vmath.Vec3,
	morph_tan_deltas:    [dynamic]vmath.Vec3,
	bind_uvs:            [dynamic]vmath.Vec2,
	bind_uv1s:           [dynamic]vmath.Vec2,
	bind_colors:         [dynamic]vmath.Vec4,
	morph_uv_deltas:     [dynamic]vmath.Vec2,
	morph_uv1_deltas:    [dynamic]vmath.Vec2,
	morph_color_deltas:  [dynamic]vmath.Vec4,
	rigs:                []^Skin_Rig,
	node_rig:            int, // index in rigs of the rig that moves nodes, or -1
	node_moves:          []bool, // nodes an animation transforms, directly or above
	node_morphs:         []bool, // nodes with animated morph weights
	any_tangent_missing: bool,
}

@(private)
build_destroy :: proc(state: ^Build_State) {
	meshes.destroy(&state.mesh)
	delete(state.needs_normals)
	delete(state.path)
	delete(state.visited)
	delete(state.node_worlds)
	delete(state.bind_positions)
	delete(state.bind_normals)
	delete(state.bind_tangents)
	delete(state.bind_joints)
	delete(state.bind_weights)
	delete(state.morph_pos_deltas)
	delete(state.morph_norm_deltas)
	delete(state.morph_tan_deltas)
	delete(state.bind_uvs)
	delete(state.bind_uv1s)
	delete(state.bind_colors)
	delete(state.morph_uv_deltas)
	delete(state.morph_uv1_deltas)
	delete(state.morph_color_deltas)
	for rig in state.rigs {
		skin_rig_destroy(rig)
	}

	delete(state.rigs)
	delete(state.records)
}

@(private)
read_morph_delta_vals :: proc(
	state: ^Build_State,
	target: json.Object,
	key: string,
	vertex_count: int,
	expected_components: int,
) -> (
	vals: []f32,
	present: bool,
	err: asset.Error,
) {
	index, idx_err := int_field(target, key, -1)
	if idx_err != .None {
		return nil, false, idx_err
	}
	if index < 0 {
		return nil, false, .None
	}

	v, count, comps, read_err := accessor_f32(state.doc, index, true)
	if read_err != .None {
		logs.debug(.Gltf, "in morph target attribute %s, accessor %d", key, index)
		return nil, false, read_err
	}
	if comps != expected_components || count != vertex_count {
		delete(v, state.doc.allocator)
		return nil, false, asset.fail(
			.Gltf,
			.MalformedGltf,
			"morph target %s: accessor %d has %d elements of %d components, must be %d elements of %d",
			key,
			index,
			count,
			comps,
			vertex_count,
			expected_components,
		)
	}
	return v, true, .None
}
