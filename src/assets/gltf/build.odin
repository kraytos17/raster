package gltf

import "base:runtime"
import json "core:encoding/json"
import cm "core:math"
import "src:assets"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing assets.Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is
@(private = "file")
rigs_cleanup :: proc(
	state: ^Build_State,
	parents: []int,
	rest_t: []vmath.Vec3,
	rest_r: []vmath.Vec4,
	rest_s: []vmath.Vec3,
	rest_local: []vmath.Mat4,
	anims: []Animation,
) {
	delete(parents)
	delete(rest_t)
	delete(rest_r)
	delete(rest_s)
	delete(rest_local)
	for anim in anims {
		for sampler in anim.samplers {
			delete(sampler.times)
			delete(sampler.output)
		}

		delete(anim.samplers)
		delete(anim.channels)
	}

	delete(anims)
	for rig in state.rigs {
		skin_rig_destroy(rig)
	}

	delete(state.rigs)
	state.rigs = nil
}

// Builds one Skin_Rig per skin plus the shared hierarchy/rest/animation
// arrays (owned by rig 0). Only called when the document has skins.
@(private)
build_rigs :: proc(
	state: ^Build_State,
	nodes: json.Array,
	skins: json.Array,
	allocator: runtime.Allocator,
) -> assets.Asset_Error {
	doc := state.doc
	node_count := len(nodes)
	parents := make([]int, node_count, allocator)
	rest_t := make([]vmath.Vec3, node_count, allocator)
	rest_r := make([]vmath.Vec4, node_count, allocator)
	rest_s := make([]vmath.Vec3, node_count, allocator)
	rest_local := make([]vmath.Mat4, node_count, allocator)

	anims: []Animation
	for i in 0 ..< node_count {
		parents[i] = -1
	}
	for i in 0 ..< node_count {
		node, node_err := object_at(nodes, i)
		if node_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return node_err
		}

		translation, t_err := number_array(node, "translation", 3, {0, 0, 0})
		if t_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return t_err
		}

		rotation, r_err := number_array(node, "rotation", 4, {0, 0, 0, 1})
		if r_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return r_err
		}

		scale, s_err := number_array(node, "scale", 3, {1, 1, 1})
		if s_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return s_err
		}

		rest_t[i] = {f32(translation[0]), f32(translation[1]), f32(translation[2])}
		rest_r[i] = {f32(rotation[0]), f32(rotation[1]), f32(rotation[2]), f32(rotation[3])}
		rest_s[i] = {f32(scale[0]), f32(scale[1]), f32(scale[2])}
		local_matrix, local_err := node_matrix(node)
		if local_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return local_err
		}

		rest_local[i] = local_matrix
		if children_value, present := field(node, "children"); present {
			children, children_ok := as_array(children_value)
			if !children_ok {
				rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}
			for child_value in children {
				child, child_ok := gltf_int(child_value)
				if !child_ok || child < 0 || child >= node_count {
					rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
					return .MalformedGltf
				}
				parents[child] = i
			}
		}
	}

	has_anim := false
	if anims_value, has_anims := field(doc.root, "animations"); has_anims {
		anim_values, anims_ok := as_array(anims_value)
		if !anims_ok {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return .MalformedGltf
		}
		if len(anim_values) > 0 {
			anims = make([]Animation, len(anim_values), allocator)
			for ai in 0 ..< len(anim_values) {
				anim := &anims[ai]
				anim_obj, anim_obj_err := object_at(anim_values, ai)
				if anim_obj_err != .None {
					rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
					return anim_obj_err
				}

				samplers_value, has_samplers := field(anim_obj, "samplers")
				channels_value, has_channels := field(anim_obj, "channels")
				if has_samplers || has_channels {
					sampler_values, samplers_ok := as_array(samplers_value)
					channel_values, channels_ok := as_array(channels_value)
					if !samplers_ok || !channels_ok {
						rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
						return .MalformedGltf
					}

					anim.samplers = make([]Sampler, len(sampler_values), allocator)
					for si in 0 ..< len(sampler_values) {
						sampler_obj, sampler_ok := as_object(sampler_values[si])
						if !sampler_ok {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}

						input_index, input_err := int_field(sampler_obj, "input", -1)
						output_index, output_err := int_field(sampler_obj, "output", -1)
						if input_err != .None ||
						   output_err != .None ||
						   input_index < 0 ||
						   output_index < 0 {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}

						interp_value, has_interp := field(sampler_obj, "interpolation")
						interp_name, interp_ok := interp_value.(json.String)
						interpolation: Anim_Interpolation
						if !has_interp || (interp_ok && interp_name == "LINEAR") {
							interpolation = .Linear
						} else if interp_ok && interp_name == "STEP" {
							interpolation = .Step
						} else if interp_ok && interp_name == "CUBICSPLINE" {
							interpolation = .CubicSpline
						} else {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}

						times, time_count, time_comps, times_err := accessor_f32(doc, input_index)
						if times_err != .None || time_comps != 1 {
							if times != nil {
								delete(times, doc.allocator)
							}

							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf if times_err == .None else times_err
						}

						output, output_count, out_comps, out_read_err := accessor_f32(
							doc,
							output_index,
						)
						if out_read_err != .None {
							delete(times, doc.allocator)
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return out_read_err
						}
						if interpolation == .CubicSpline && output_count != time_count * 3 {
							delete(times, doc.allocator)
							delete(output, doc.allocator)
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}
						anim.samplers[si] = {
							times         = times,
							output        = output,
							components    = out_comps,
							interpolation = interpolation,
						}
						if len(times) > 0 {
							anim.duration = max(anim.duration, times[len(times) - 1])
						}
					}

					anim.channels = make([]Channel, len(channel_values), allocator)
					written_channels := 0
					for ci in 0 ..< len(channel_values) {
						channel_obj, channel_ok := as_object(channel_values[ci])
						if !channel_ok {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}

						target_value, has_target := field(channel_obj, "target")
						target, target_ok := as_object(target_value)
						sampler_index, sampler_err := int_field(channel_obj, "sampler", -1)
						node_index, node_err := int_field(target, "node", -1)
						path_value, has_path := field(target, "path")
						path_name, path_ok := path_value.(json.String)
						if !has_target ||
						   !target_ok ||
						   sampler_err != .None ||
						   node_err != .None ||
						   sampler_index < 0 ||
						   sampler_index >= len(anim.samplers) ||
						   node_index < 0 ||
						   node_index >= node_count ||
						   !has_path ||
						   !path_ok {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}

						path: Anim_Path
						expected_comps := 3
						switch path_name {
						case "translation":
							path = .Translation
						case "rotation":
							path = .Rotation
							expected_comps = 4
						case "scale":
							path = .Scale
						case "weights":
							path = .Weights
						case:
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}
						if path != .Weights &&
						   anim.samplers[sampler_index].components != expected_comps {
							rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
							return .MalformedGltf
						}
						anim.channels[written_channels] = {
							sampler = sampler_index,
							node    = node_index,
							path    = path,
						}
						written_channels += 1
					}

					anim.channels = anim.channels[:written_channels]
					if len(anim.channels) > 0 {
						has_anim = true
					}
				}
			}
		}
	}

	max_weight_comps := 1
	for a in anims {
		for channel in a.channels {
			if channel.path == .Weights {
				max_weight_comps = max(max_weight_comps, a.samplers[channel.sampler].components)
			}
		}
	}

	state.rigs = make([]^Skin_Rig, len(skins), allocator)
	for skin_index in 0 ..< len(skins) {
		skin, skin_obj_err := object_at(skins, skin_index)
		if skin_obj_err != .None {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return skin_obj_err
		}

		joints_field, has_joints_field := field(skin, "joints")
		joint_values, joints_ok := as_array(joints_field)
		if !has_joints_field || !joints_ok || len(joint_values) == 0 {
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return .MalformedGltf
		}

		joint_nodes := make([]int, len(joint_values), allocator)
		for j in 0 ..< len(joint_values) {
			jn, jn_ok := gltf_int(joint_values[j])
			if !jn_ok || jn < 0 || jn >= node_count {
				delete(joint_nodes, allocator)
				rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}
			joint_nodes[j] = jn
		}

		ibms := make([]vmath.Mat4, len(joint_nodes), allocator)
		for j in 0 ..< len(ibms) {
			ibms[j] = vmath.identity()
		}

		ibm_index, ibm_err := int_field(skin, "inverseBindMatrices", -1)
		if ibm_err != .None {
			delete(joint_nodes, allocator)
			delete(ibms, allocator)
			rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return ibm_err
		}
		if ibm_index >= 0 {
			ibm_values, ibm_count, ibm_read_err := accessor_mat4s(doc, ibm_index)
			if ibm_read_err != .None {
				delete(joint_nodes, allocator)
				delete(ibms, allocator)
				rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return ibm_read_err
			}
			if ibm_count != len(joint_nodes) {
				delete(joint_nodes, allocator)
				delete(ibms, allocator)
				delete(ibm_values, doc.allocator)
				rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}

			delete(ibms, allocator)
			ibms = ibm_values
		}

		rig := new(Skin_Rig, allocator)
		rig.joint_nodes = joint_nodes
		rig.ibms = ibms
		rig.scratch_t = make([]vmath.Vec3, node_count, allocator)
		rig.scratch_r = make([]vmath.Vec4, node_count, allocator)
		rig.scratch_s = make([]vmath.Vec3, node_count, allocator)
		rig.scratch_locals = make([]vmath.Mat4, node_count, allocator)
		rig.scratch_mats = make([]vmath.Mat4, len(joint_nodes), allocator)
		rig.scratch_path = make([]int, node_count, allocator)
		rig.scratch_weights = make([]f32, max_weight_comps, allocator)
		state.rigs[skin_index] = rig
	}
	if len(state.rigs) == 0 {
		rig := new(Skin_Rig, allocator)
		rig.joint_nodes = make([]int, 0, allocator)
		rig.ibms = make([]vmath.Mat4, 0, allocator)
		rig.scratch_t = make([]vmath.Vec3, node_count, allocator)
		rig.scratch_r = make([]vmath.Vec4, node_count, allocator)
		rig.scratch_s = make([]vmath.Vec3, node_count, allocator)
		rig.scratch_locals = make([]vmath.Mat4, node_count, allocator)
		rig.scratch_mats = make([]vmath.Mat4, 0, allocator)
		rig.scratch_path = make([]int, node_count, allocator)
		rig.scratch_weights = make([]f32, max_weight_comps, allocator)
		state.rigs = make([]^Skin_Rig, 1, allocator)
		state.rigs[0] = rig
	}
	if len(state.rigs) > 0 {
		owner := state.rigs[0]
		owner.parents = parents
		owner.rest_t = rest_t
		owner.rest_r = rest_r
		owner.rest_s = rest_s
		owner.rest_local = rest_local
		owner.anims = anims
		owner.has_anim = has_anim
		owner.owns_shared = true
		for rig in state.rigs[1:] {
			rig.parents = parents
			rig.rest_t = rest_t
			rig.rest_r = rest_r
			rig.rest_s = rest_s
			rig.rest_local = rest_local
			rig.anims = anims
			rig.has_anim = has_anim
		}
	}
	return .None
}

@(private = "file")
weights_field :: proc(
	obj: json.Object,
) -> (
	values: []f32,
	present: bool,
	err: assets.Asset_Error,
) {
	value, has := field(obj, "weights")
	if !has {
		return nil, false, .None
	}

	arr, ok := as_array(value)
	if !ok {
		return nil, true, .MalformedGltf
	}

	values = make([]f32, len(arr), context.temp_allocator)
	for i in 0 ..< len(arr) {
		number, num_ok := float(arr[i])
		if !num_ok {
			return nil, true, .MalformedGltf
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
	err: assets.Asset_Error,
) {
	// Values are returned in a temp-allocator slice owned by the caller frame;
	// all callers are within one parse_gltf_bytes call.
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	arr, ok := as_array(value)
	if !ok || len(arr) != expected {
		return nil, .MalformedGltf
	}

	values = make([]f64, expected, context.temp_allocator)
	for index in 0 ..< expected {
		number, num_ok := float(arr[index])
		if !num_ok {
			return nil, .MalformedGltf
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

@(private = "file")
node_matrix :: proc(node: json.Object) -> (vmath.Mat4, assets.Asset_Error) {
	if matrix_value, present := field(node, "matrix"); present {
		arr, ok := as_array(matrix_value)
		if !ok || len(arr) != 16 {
			return {}, .MalformedGltf
		}

		result: vmath.Mat4
		for column in 0 ..< 4 {
			for row in 0 ..< 4 {
				number, num_ok := float(arr[column * 4 + row])
				if !num_ok {
					return {}, .MalformedGltf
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
@(private = "file")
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

Submesh :: struct {
	mesh:                 assets.Mesh,
	material:             assets.Loaded_Pbr_Material,
	variant_materials:    [dynamic]assets.Loaded_Pbr_Material,
	variant_present:      []bool,
	bind_positions:       [dynamic]vmath.Vec3,
	bind_normals:         [dynamic]vmath.Vec3,
	bind_tangents:        [dynamic]vmath.Vec4,
	bind_joints:          [dynamic]u32,
	bind_weights:         [dynamic]f32,
	skin_rig:             ^Skin_Rig,
	rig_owned:            bool,
	bind_normals_valid:   bool,
	bind_tangents_valid:  bool,
	morph_positions:      [dynamic]vmath.Vec3,
	morph_normals:        [dynamic]vmath.Vec3,
	morph_tangents:       [dynamic]vmath.Vec3,
	bind_uvs:             [dynamic]vmath.Vec2,
	bind_uv1s:            [dynamic]vmath.Vec2,
	bind_colors:          [dynamic]vmath.Vec4,
	morph_uvs:            [dynamic]vmath.Vec2,
	morph_uv1s:           [dynamic]vmath.Vec2,
	morph_colors:         [dynamic]vmath.Vec4,
	morph_count:          int,
	morph_node:           int,
	morph_weights_static: []f32,
	morph_normals_valid:  bool,
	morph_tangents_valid: bool,
	morph_uvs_valid:      bool,
	morph_uv1s_valid:     bool,
	morph_colors_valid:   bool,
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
	morph_count:              int,
	morph_start:              int,
	morph_weights:            []f32,
	morph_normals_complete:   bool,
	morph_tangents_complete:  bool,
	morph_uvs_complete:       bool,
	morph_uv1s_complete:      bool,
	morph_colors_complete:    bool,
	variant_materials:        []int,
}

Build_State :: struct {
	doc:                 ^Doc,
	mesh:                assets.Mesh,
	records:             [dynamic]Prim_Record,
	needs_normals:       [dynamic][2]int,
	path:                [dynamic]int,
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
	any_tangent_missing: bool,
}

@(private)
build_destroy :: proc(state: ^Build_State) {
	assets.mesh_destroy(&state.mesh)
	delete(state.needs_normals)
	delete(state.path)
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
	err: assets.Asset_Error,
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
		return nil, false, read_err
	}
	if comps != expected_components || count != vertex_count {
		delete(v, state.doc.allocator)
		return nil, false, .MalformedGltf
	}
	return v, true, .None
}

@(private)
build_skin_data :: proc(
	state: ^Build_State,
	attributes: json.Object,
	skin_index: int,
	vertex_count: int,
) -> (
	skin_mats: []vmath.Mat4,
	ibms: []vmath.Mat4,
	joint_values: []u32,
	weight_values: []f32,
	err: assets.Asset_Error,
) {
	doc := state.doc
	// Static skinning: per-joint skin matrices (joint world x IBM), blended
	// per vertex below. The mesh-node world transform does not apply.
	joints_index, joints_err := int_field(attributes, "JOINTS_0", -1)
	if joints_err != .None {
		return nil, nil, nil, nil, joints_err
	}

	weights_index, weights_err := int_field(attributes, "WEIGHTS_0", -1)
	if weights_err != .None {
		return nil, nil, nil, nil, weights_err
	}
	if (joints_index >= 0) != (weights_index >= 0) {
		return nil, nil, nil, nil, .MalformedGltf
	}
	if joints_index >= 0 {
		if skin_index < 0 {
			return nil, nil, nil, nil, .MalformedGltf
		}

		skins, skins_err := array_field(doc.root, "skins")
		if skins_err != .None {
			return nil, nil, nil, nil, skins_err
		}

		skin, skin_obj_err := object_at(skins, skin_index)
		if skin_obj_err != .None {
			return nil, nil, nil, nil, skin_obj_err
		}

		joints_field, has_joints_field := field(skin, "joints")
		if !has_joints_field {
			return nil, nil, nil, nil, .MalformedGltf
		}

		joint_nodes, joints_ok := as_array(joints_field)
		if !joints_ok || len(joint_nodes) == 0 {
			return nil, nil, nil, nil, .MalformedGltf
		}

		joint_node_indices := make([dynamic]int, 0, len(joint_nodes), context.temp_allocator)
		for entry in joint_nodes {
			jn, jn_ok := gltf_int(entry)
			if !jn_ok || jn < 0 || jn >= len(state.node_worlds) {
				return nil, nil, nil, nil, .MalformedGltf
			}
			append(&joint_node_indices, jn)
		}

		ibm_index, ibm_err := int_field(skin, "inverseBindMatrices", -1)
		if ibm_err != .None {
			return nil, nil, nil, nil, ibm_err
		}
		if ibm_index >= 0 {
			ibm_values, ibm_count, ibm_read_err := accessor_mat4s(doc, ibm_index)
			if ibm_read_err != .None {
				return nil, nil, nil, nil, ibm_read_err
			}
			if ibm_count != len(joint_node_indices) {
				delete(ibm_values, doc.allocator)
				return nil, nil, nil, nil, .MalformedGltf
			}
			ibms = ibm_values
		}

		skin_mats = make([]vmath.Mat4, len(joint_node_indices), doc.allocator)
		for j in 0 ..< len(joint_node_indices) {
			ibm := ibms[j] if ibms != nil else vmath.identity()
			skin_mats[j] = vmath.mul_mat_mat(state.node_worlds[joint_node_indices[j]], ibm)
		}

		jv, jc, j_read_err := accessor_joints(doc, joints_index)
		if j_read_err != .None || jc != vertex_count {
			delete(skin_mats, doc.allocator)
			if ibms != nil {
				delete(ibms, doc.allocator)
			}
			if jv != nil {
				delete(jv, doc.allocator)
			}
			if j_read_err != .None {
				return nil, nil, nil, nil, j_read_err
			}
			return nil, nil, nil, nil, .MalformedGltf
		}

		joint_values = jv
		wv, wc, w_comps, w_read_err := accessor_f32(doc, weights_index)
		if w_read_err != .None || w_comps != 4 || wc != vertex_count {
			delete(skin_mats, doc.allocator)
			if ibms != nil {
				delete(ibms, doc.allocator)
			}

			delete(joint_values, doc.allocator)
			if wv != nil {
				delete(wv, doc.allocator)
			}
			if w_read_err != .None {
				return nil, nil, nil, nil, w_read_err
			}
			return nil, nil, nil, nil, .MalformedGltf
		}
		weight_values = wv
	}
	return skin_mats, ibms, joint_values, weight_values, .None
}

@(private)
Prim_Vertex_Ctx :: struct {
	state:            ^Build_State,
	vertex_count:     int,
	world:            vmath.Mat4,
	positions:        []f32,
	normals:          []f32,
	tangents:         []f32,
	uvs:              []f32,
	uv1s:             []f32,
	colors:           []f32,
	color_components: int,
	has_normals:      bool,
	has_uvs:          bool,
	has_uv1s:         bool,
	has_tangents:     bool,
	skin_mats:        []vmath.Mat4,
	joint_values:     []u32,
	weight_values:    []f32,
	normal_rows:      [3]vmath.Vec3,
	determinant:      f32,
	bind_pos_src:     []f32,
	bind_norm_src:    []f32,
	bind_tan_src:     []f32,
	bind_uv_src:      []f32,
	bind_uv1_src:     []f32,
	bind_color_src:   []f32,
}

@(private)
append_primitive_vertices :: proc(ctx: ^Prim_Vertex_Ctx) -> assets.Asset_Error {
	state := ctx.state
	for vertex in 0 ..< ctx.vertex_count {
		src := vertex * 3
		transform := ctx.world
		skin_weights: [4]f32
		if ctx.skin_mats != nil {
			sum: f32
			for c in 0 ..< 4 {
				sum += ctx.weight_values[vertex * 4 + c]
			}
			if !(sum > 0) || sum > 1e30 {
				return .MalformedGltf
			}

			blended: vmath.Mat4
			for c in 0 ..< 4 {
				joint := ctx.joint_values[vertex * 4 + c]
				if int(joint) >= len(ctx.skin_mats) {
					return .MalformedGltf
				}

				w := ctx.weight_values[vertex * 4 + c] / sum
				skin_weights[c] = w
				if w == 0 {
					continue
				}

				m := ctx.skin_mats[joint]
				for col in 0 ..< 4 {
					for row in 0 ..< 4 {
						blended[col][row] += m[col][row] * w
					}
				}
			}
			transform = blended
		}

		p := vmath.mul_mat_vec(
			transform,
			{ctx.positions[src], ctx.positions[src + 1], ctx.positions[src + 2], 1},
		)
		append(&state.mesh.positions, vmath.Vec3{p.x, p.y, p.z})
		if ctx.has_uvs {
			append(&state.mesh.uvs, vmath.Vec2{ctx.uvs[vertex * 2], ctx.uvs[vertex * 2 + 1]})
			append(
				&state.bind_uvs,
				vmath.Vec2{ctx.bind_uv_src[vertex * 2], ctx.bind_uv_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uvs, vmath.Vec2{0, 0})
			append(&state.bind_uvs, vmath.Vec2{0, 0})
		}
		if ctx.has_uv1s {
			append(&state.mesh.uv1s, vmath.Vec2{ctx.uv1s[vertex * 2], ctx.uv1s[vertex * 2 + 1]})
			append(
				&state.bind_uv1s,
				vmath.Vec2{ctx.bind_uv1_src[vertex * 2], ctx.bind_uv1_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uv1s, vmath.Vec2{0, 0})
			append(&state.bind_uv1s, vmath.Vec2{0, 0})
		}
		if ctx.has_normals {
			n := vmath.Vec3{ctx.normals[src], ctx.normals[src + 1], ctx.normals[src + 2]}
			transformed: vmath.Vec3
			if ctx.skin_mats != nil {
				t := vmath.mul_mat_vec(transform, {n.x, n.y, n.z, 0})
				transformed = {t.x, t.y, t.z}
			} else {
				transformed = vmath.Vec3 {
					vmath.dot(ctx.normal_rows[0], n),
					vmath.dot(ctx.normal_rows[1], n),
					vmath.dot(ctx.normal_rows[2], n),
				}
			}
			append(&state.mesh.normals, vmath.normalize(transformed))
		} else {
			append(&state.mesh.normals, vmath.Vec3{0, 0, 1})
		}
		if ctx.has_tangents {
			t_src := vertex * 4
			tangent := vmath.Vec3 {
				ctx.tangents[t_src],
				ctx.tangents[t_src + 1],
				ctx.tangents[t_src + 2],
			}

			transformed := vmath.mul_mat_vec(transform, {tangent.x, tangent.y, tangent.z, 0})
			handedness := ctx.tangents[t_src + 3]
			if ctx.skin_mats == nil && ctx.determinant < 0 {
				handedness = -handedness
			}

			nt := vmath.normalize(vmath.Vec3{transformed.x, transformed.y, transformed.z})
			append(&state.mesh.tangents, vmath.Vec4{nt.x, nt.y, nt.z, handedness})
		}
		if ctx.colors != nil {
			c_src := vertex * ctx.color_components
			alpha := ctx.colors[c_src + 3] if ctx.color_components == 4 else f32(1)
			base_alpha := ctx.bind_color_src[c_src + 3] if ctx.color_components == 4 else f32(1)
			append(
				&state.mesh.colors,
				vmath.Vec4{ctx.colors[c_src], ctx.colors[c_src + 1], ctx.colors[c_src + 2], alpha},
			)
			append(
				&state.bind_colors,
				vmath.Vec4 {
					ctx.bind_color_src[c_src],
					ctx.bind_color_src[c_src + 1],
					ctx.bind_color_src[c_src + 2],
					base_alpha,
				},
			)
		} else {
			append(&state.mesh.colors, vmath.Vec4{1, 1, 1, 1})
			append(&state.bind_colors, vmath.Vec4{1, 1, 1, 1})
		}

		// Bind-pose mirrors (raw local space) for animation re-skinning.
		append(
			&state.bind_positions,
			vmath.Vec3 {
				ctx.bind_pos_src[src],
				ctx.bind_pos_src[src + 1],
				ctx.bind_pos_src[src + 2],
			},
		)
		if ctx.has_normals {
			append(
				&state.bind_normals,
				vmath.Vec3 {
					ctx.bind_norm_src[src],
					ctx.bind_norm_src[src + 1],
					ctx.bind_norm_src[src + 2],
				},
			)
		} else {
			append(&state.bind_normals, vmath.Vec3{0, 0, 1})
		}
		if ctx.has_tangents {
			bt_src := vertex * 4
			append(
				&state.bind_tangents,
				vmath.Vec4 {
					ctx.bind_tan_src[bt_src],
					ctx.bind_tan_src[bt_src + 1],
					ctx.bind_tan_src[bt_src + 2],
					ctx.bind_tan_src[bt_src + 3],
				},
			)
		} else {
			append(&state.bind_tangents, vmath.Vec4{1, 0, 0, 1})
		}
		if ctx.skin_mats != nil {
			for c in 0 ..< 4 {
				append(&state.bind_joints, ctx.joint_values[vertex * 4 + c])
				append(&state.bind_weights, skin_weights[c])
			}
		} else {
			for c in 0 ..< 4 {
				append(&state.bind_joints, 0)
				append(&state.bind_weights, f32(1) if c == 0 else f32(0))
			}
		}
	}
	return .None
}

@(private)
primitive_variant_materials :: proc(
	state: ^Build_State,
	primitive: json.Object,
) -> (
	variant_materials: []int,
	err: assets.Asset_Error,
) {
	variant_count := 0
	if root_ext_value, has_root_ext := field(state.doc.root, "extensions"); has_root_ext {
		if root_ext_obj, root_ext_ok := as_object(root_ext_value); root_ext_ok {
			if root_pl_value, has_root_pl := field(root_ext_obj, "KHR_materials_variants");
			   has_root_pl {
				if root_pl_obj, root_pl_ok := as_object(root_pl_value); root_pl_ok {
					if variants_value, has_variants := field(root_pl_obj, "variants");
					   has_variants {
						if variants_arr, variants_ok := as_array(variants_value); variants_ok {
							variant_count = len(variants_arr)
						}
					}
				}
			}
		}
	}
	if variant_count > 0 {
		variant_materials = make([]int, variant_count, context.temp_allocator)
		for vi in 0 ..< variant_count {
			variant_materials[vi] = -1
		}

		materials_count := 0
		if mats, mats_err := array_field(state.doc.root, "materials"); mats_err == .None {
			materials_count = len(mats)
		}
		if prim_ext_value, has_prim_ext := field(primitive, "extensions"); has_prim_ext {
			prim_ext_obj, prim_ext_ok := as_object(prim_ext_value)
			if !prim_ext_ok {
				return nil, .MalformedGltf
			}
			if prim_pl_value, has_prim_pl := field(prim_ext_obj, "KHR_materials_variants");
			   has_prim_pl {
				prim_pl_obj, prim_pl_ok := as_object(prim_pl_value)
				if !prim_pl_ok {
					return nil, .MalformedGltf
				}
				if mappings_value, has_mappings := field(prim_pl_obj, "mappings"); has_mappings {
					mappings, mappings_ok := as_array(mappings_value)
					if !mappings_ok {
						return nil, .MalformedGltf
					}
					for mapping_value in mappings {
						mapping, mapping_ok := as_object(mapping_value)
						if !mapping_ok {
							return nil, .MalformedGltf
						}

						mat_idx, mat_idx_err := int_field(mapping, "material", -1)
						if mat_idx_err != .None {
							return nil, mat_idx_err
						}

						var_idx, var_idx_err := int_field(mapping, "variant", -1)
						if var_idx_err != .None {
							return nil, var_idx_err
						}
						if mat_idx < 0 ||
						   mat_idx >= materials_count ||
						   var_idx < 0 ||
						   var_idx >= variant_count {
							return nil, .MalformedGltf
						}
						if variant_materials[var_idx] >= 0 {
							return nil, .MalformedGltf
						}
						variant_materials[var_idx] = mat_idx
					}
				}
			}
		}
	}
	return variant_materials, .None
}

append_primitive :: proc(
	state: ^Build_State,
	primitive: json.Object,
	world: vmath.Mat4,
	skin_index: int,
	node_index: int,
	morph_weights: []f32,
) -> assets.Asset_Error {
	doc := state.doc
	prim_mode := 4
	if mode_value, present := field(primitive, "mode"); present {
		mode, mode_ok := gltf_int(mode_value)
		if !mode_ok {
			return .MalformedGltf
		}
		if mode != 4 && mode != 5 && mode != 6 {
			return .UnsupportedGltf
		}
		prim_mode = mode
	}

	attributes_value, has_attributes := field(primitive, "attributes")
	if !has_attributes {
		return .MalformedGltf
	}

	attributes, attrs_ok := as_object(attributes_value)
	if !attrs_ok {
		return .MalformedGltf
	}

	pos_index, pos_ok := int_field(attributes, "POSITION", -1)
	if pos_ok != .None || pos_index < 0 {
		return .MalformedGltf
	}

	positions, vertex_count, pos_components, pos_err := accessor_f32(doc, pos_index, true)
	if pos_err != .None {
		return pos_err
	}

	defer delete(positions, doc.allocator)
	if pos_components != 3 {
		return .MalformedGltf
	}

	normals, has_normals, normals_err := accessor_optional(state, attributes, "NORMAL", 3)
	if normals_err != .None {
		return normals_err
	}
	defer if has_normals { delete(normals, doc.allocator) }

	uvs, has_uvs, uvs_err := accessor_optional(state, attributes, "TEXCOORD_0", 2, true)
	if uvs_err != .None {
		return uvs_err
	}
	defer if has_uvs { delete(uvs, doc.allocator) }

	uv1s, has_uv1s, uv1s_err := accessor_optional(state, attributes, "TEXCOORD_1", 2, true)
	if uv1s_err != .None {
		return uv1s_err
	}
	defer if has_uv1s { delete(uv1s, doc.allocator) }

	tangents, has_tangents, tangents_err := accessor_optional(state, attributes, "TANGENT", 4)
	if tangents_err != .None {
		return tangents_err
	}
	defer if has_tangents { delete(tangents, doc.allocator) }

	colors: []f32
	color_components := 0
	{
		color_index, color_index_err := int_field(attributes, "COLOR_0", -1)
		if color_index_err != .None {
			return color_index_err
		}
		if color_index >= 0 {
			color_vals, color_count, comps, acc_err := accessor_f32(doc, color_index)
			if acc_err != .None {
				return acc_err
			}
			if (comps != 3 && comps != 4) || color_count != vertex_count {
				delete(color_vals, doc.allocator)
				return .MalformedGltf
			}

			colors = color_vals
			color_components = comps
		}
	}
	defer if colors != nil { delete(colors, doc.allocator) }

	skin_mats, ibms, joint_values, weight_values, skin_err := build_skin_data(
		state,
		attributes,
		skin_index,
		vertex_count,
	)
	if skin_err != .None {
		return skin_err
	}
	defer if skin_mats != nil { delete(skin_mats, doc.allocator) }
	defer if ibms != nil { delete(ibms, doc.allocator) }
	defer if joint_values != nil { delete(joint_values, doc.allocator) }
	defer if weight_values != nil { delete(weight_values, doc.allocator) }
	if has_normals && len(normals) != vertex_count * 3 {
		return .MalformedGltf
	}
	if has_uvs && len(uvs) != vertex_count * 2 {
		return .MalformedGltf
	}
	if has_tangents && len(tangents) != vertex_count * 4 {
		return .MalformedGltf
	}

	// Morph targets: static application into the raw attributes, plus
	// unmorphed base snapshots (bind appends read these) and per-target
	// delta storage for weight animation. Deltas are applied before
	// skinning/world transforms in the loop below.
	morph_result, morph_err := apply_morph_targets(
		state,
		primitive,
		morph_weights,
		vertex_count,
		positions,
		normals,
		tangents,
		uvs,
		uv1s,
		colors,
		has_uvs,
		has_uv1s,
		has_normals,
		has_tangents,
		color_components,
	)
	if morph_err != .None {
		return morph_err
	}

	prim_morph_count := morph_result.count
	prim_morph_start := morph_result.start
	prim_morph_normals_complete := morph_result.normals_complete
	prim_morph_tangents_complete := morph_result.tangents_complete
	prim_morph_uvs_complete := morph_result.uvs_complete
	prim_morph_uv1s_complete := morph_result.uv1s_complete
	prim_morph_colors_complete := morph_result.colors_complete
	bind_pos_src := morph_result.bind_pos
	bind_norm_src := morph_result.bind_norm
	bind_tan_src := morph_result.bind_tan
	bind_uv_src := morph_result.bind_uv
	bind_uv1_src := morph_result.bind_uv1
	bind_color_src := morph_result.bind_color
	normal_rows, determinant := normal_matrix(world)
	if skin_mats == nil && determinant == 0 {
		return .UnsupportedGltf
	}

	base := len(state.mesh.positions)
	vert_ctx := Prim_Vertex_Ctx {
		state            = state,
		vertex_count     = vertex_count,
		world            = world,
		positions        = positions,
		normals          = normals,
		tangents         = tangents,
		uvs              = uvs,
		uv1s             = uv1s,
		colors           = colors,
		color_components = color_components,
		has_normals      = has_normals,
		has_uvs          = has_uvs,
		has_uv1s         = has_uv1s,
		has_tangents     = has_tangents,
		skin_mats        = skin_mats,
		joint_values     = joint_values,
		weight_values    = weight_values,
		normal_rows      = normal_rows,
		determinant      = determinant,
		bind_pos_src     = bind_pos_src,
		bind_norm_src    = bind_norm_src,
		bind_tan_src     = bind_tan_src,
		bind_uv_src      = bind_uv_src,
		bind_uv1_src     = bind_uv1_src,
		bind_color_src   = bind_color_src,
	}
	if vert_err := append_primitive_vertices(&vert_ctx); vert_err != .None {
		return vert_err
	}
	if !has_normals {
		append(&state.needs_normals, [2]int{base, base + vertex_count})
	}
	if !has_tangents {
		state.any_tangent_missing = true
	}

	index_start, emit_err := emit_primitive_indices(
		state,
		doc,
		primitive,
		prim_mode,
		vertex_count,
		base,
	)
	if emit_err != .None {
		return emit_err
	}

	material_index, material_err := int_field(primitive, "material", -1)
	if material_err != .None {
		return material_err
	}

	variant_materials, variant_err := primitive_variant_materials(state, primitive)
	if variant_err != .None {
		return variant_err
	}
	append(
		&state.records,
		Prim_Record {
			vert_start = base,
			vert_count = vertex_count,
			index_start = index_start,
			index_count = len(state.mesh.indices) - index_start,
			material_index = material_index,
			skin_index = skin_index,
			skinned = skin_mats != nil,
			has_normals = has_normals,
			has_tangents = has_tangents,
			node_index = node_index,
			morph_count = prim_morph_count,
			morph_start = prim_morph_start,
			morph_weights = morph_weights,
			morph_normals_complete = prim_morph_normals_complete,
			morph_tangents_complete = prim_morph_tangents_complete,
			morph_uvs_complete = prim_morph_uvs_complete,
			morph_uv1s_complete = prim_morph_uv1s_complete,
			morph_colors_complete = prim_morph_colors_complete,
			variant_materials = variant_materials,
		},
	)
	return .None
}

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
