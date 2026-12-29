package gltf

import "base:runtime"
import "core:encoding/json"
import "src:asset"
import "src:logs"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is
@(private = "file")
rigs_cleanup :: proc(state: ^Build_State, shared: ^Rig_Shared) {
	delete(shared.parents)
	delete(shared.rest_t)
	delete(shared.rest_r)
	delete(shared.rest_s)
	delete(shared.rest_local)
	for anim in shared.anims {
		for sampler in anim.samplers {
			delete(sampler.times)
			delete(sampler.output)
		}

		delete(anim.samplers)
		delete(anim.channels)
	}

	delete(shared.anims)
	free(shared)
	for rig in state.rigs {
		skin_rig_destroy(rig)
	}

	delete(state.rigs)
	state.rigs = nil
}

// Builds one Skin_Rig per skin, one without joints for moving nodes if anything
// is animated, and the hierarchy/rest/animation arrays they share.
@(private)
build_rigs :: proc(
	state: ^Build_State,
	nodes: json.Array,
	skins: json.Array,
	allocator: runtime.Allocator,
) -> asset.Error {
	shared := new(Rig_Shared, allocator)
	err := fill_rigs(state, shared, nodes, skins, allocator)
	if err != .None || len(state.rigs) == 0 {
		rigs_cleanup(state, shared)
		return err
	}

	shared.refs = len(state.rigs)
	for rig in state.rigs {
		rig.shared = shared
	}
	logs.debug(
		.Gltf,
		"%d skins and %d animations over %d nodes",
		len(skins),
		len(shared.anims),
		len(nodes),
	)
	return .None
}

// Fills `shared` and `state.rigs`. On error they hold whatever was built, for
// the caller to clean up.
@(private = "file")
fill_rigs :: proc(
	state: ^Build_State,
	shared: ^Rig_Shared,
	nodes: json.Array,
	skins: json.Array,
	allocator: runtime.Allocator,
) -> asset.Error {
	doc := state.doc
	node_count := len(nodes)
	parse_node_rests(shared, nodes, allocator) or_return
	parse_animations(doc, shared, node_count, allocator) or_return
	max_weight_comps := 1
	for a in shared.anims {
		for channel in a.channels {
			if channel.path == .Weights {
				max_weight_comps = max(
					max_weight_comps,
					a.samplers[channel.sampler].weights_components,
				)
			}
		}
	}

	state.skin_count = len(skins)
	state.rigs = make([]^Skin_Rig, len(skins) + (1 if shared.has_anim else 0), allocator)
	for skin_index in 0 ..< len(skins) {
		state.rigs[skin_index] = build_skin_rig(
			doc,
			skins,
			skin_index,
			node_count,
			max_weight_comps,
			allocator,
		) or_return
	}
	if shared.has_anim {
		state.node_rig = len(skins)
		state.rigs[state.node_rig] = new_rig(
			make([]int, 0, allocator),
			make([]vmath.Mat4, 0, allocator),
			node_count,
			max_weight_comps,
			allocator,
		)
	}

	mark_animated_nodes(state, shared.parents, shared.anims)
	return .None
}

// Rest transforms, local matrices and parent links of every node.
@(private = "file")
parse_node_rests :: proc(
	shared: ^Rig_Shared,
	nodes: json.Array,
	allocator: runtime.Allocator,
) -> (
	err: asset.Error,
) {
	node_count := len(nodes)
	shared.parents = make([]int, node_count, allocator)
	shared.rest_t = make([]vmath.Vec3, node_count, allocator)
	shared.rest_r = make([]vmath.Vec4, node_count, allocator)
	shared.rest_s = make([]vmath.Vec3, node_count, allocator)
	shared.rest_local = make([]vmath.Mat4, node_count, allocator)
	for i in 0 ..< node_count {
		shared.parents[i] = -1
	}
	for i in 0 ..< node_count {
		defer if err != .None {
			logs.debug(.Gltf, "in node %d", i)
		}
		node := object_at(nodes, i) or_return
		translation: [3]f64 = {0, 0, 0}
		rotation: [4]f64 = {0, 0, 0, 1}
		scale: [3]f64 = {1, 1, 1}
		if _, num_err := numbers(node, "translation", translation[:]); num_err != .None {
			return num_err
		}
		if _, num_err := numbers(node, "rotation", rotation[:]); num_err != .None {
			return num_err
		}
		if _, num_err := numbers(node, "scale", scale[:]); num_err != .None {
			return num_err
		}
		shared.rest_t[i] = {f32(translation[0]), f32(translation[1]), f32(translation[2])}
		shared.rest_r[i] = {f32(rotation[0]), f32(rotation[1]), f32(rotation[2]), f32(rotation[3])}
		shared.rest_s[i] = {f32(scale[0]), f32(scale[1]), f32(scale[2])}
		shared.rest_local[i] = node_matrix(node) or_return
		if children_value, present := field(node, "children"); present {
			children, children_ok := as_array(children_value)
			if !children_ok {
				return asset.fail(.Gltf, .MalformedGltf, "node %d: children is not an array", i)
			}
			for child_value in children {
				child, child_ok := gltf_int(child_value)
				if !child_ok || child < 0 || child >= node_count {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"node %d: child %v is not a node index from 0 to %d",
						i,
						child_value,
						node_count - 1,
					)
				}
				if shared.parents[child] >= 0 {
					logs.warn(
						.Gltf,
						"node %d is a child of both node %d and node %d, the last one is used",
						child,
						shared.parents[child],
						i,
					)
				}
				shared.parents[child] = i
			}
		}
	}
	return .None
}

@(private = "file")
parse_animations :: proc(
	doc: ^Doc,
	shared: ^Rig_Shared,
	node_count: int,
	allocator: runtime.Allocator,
) -> asset.Error {
	anims_value, has_anims := field(doc.root, "animations")
	if !has_anims {
		return .None
	}

	anim_values, anims_ok := as_array(anims_value)
	if !anims_ok {
		return asset.fail(.Gltf, .MalformedGltf, "animations is not an array")
	}
	if len(anim_values) == 0 {
		return .None
	}

	shared.anims = make([]Animation, len(anim_values), allocator)
	for &anim, ai in shared.anims {
		anim_obj, anim_err := object_at(anim_values, ai)
		if anim_err != .None {
			logs.debug(.Gltf, "in animation %d", ai)
			return anim_err
		}
		samplers_value, has_samplers := field(anim_obj, "samplers")
		channels_value, has_channels := field(anim_obj, "channels")
		if !has_samplers && !has_channels {
			logs.debug(.Gltf, "animation %d has neither samplers nor channels, skipped", ai)
			continue
		}

		sampler_values, samplers_ok := as_array(samplers_value)
		channel_values, channels_ok := as_array(channels_value)
		if !samplers_ok || !channels_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"animation %d: samplers is an array: %v, channels is an array: %v, both must be",
				ai,
				samplers_ok,
				channels_ok,
			)
		}

		anim.samplers = make([]Sampler, len(sampler_values), allocator)
		for &sampler, si in anim.samplers {
			sampler_err: asset.Error
			sampler, sampler_err = parse_anim_sampler(doc, sampler_values[si])
			if sampler_err != .None {
				logs.debug(.Gltf, "in animation %d, sampler %d", ai, si)
				return sampler_err
			}
			if len(sampler.times) > 0 {
				anim.duration = max(anim.duration, sampler.times[len(sampler.times) - 1])
			}
		}

		anim.channels = make([]Channel, len(channel_values), allocator)
		for &channel, ci in anim.channels {
			channel_err: asset.Error
			channel, channel_err = parse_anim_channel(
				channel_values[ci],
				anim.samplers,
				node_count,
			)
			if channel_err != .None {
				logs.debug(.Gltf, "in animation %d, channel %d", ai, ci)
				return channel_err
			}
		}
		if len(anim.channels) > 0 {
			shared.has_anim = true
		}
	}
	return .None
}

@(private = "file")
parse_anim_sampler :: proc(doc: ^Doc, value: json.Value) -> (sampler: Sampler, err: asset.Error) {
	sampler_obj, sampler_ok := as_object(value)
	if !sampler_ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation sampler is not a JSON object")
	}

	input_index, input_err := int_field(sampler_obj, "input", -1)
	output_index, output_err := int_field(sampler_obj, "output", -1)
	if input_err != .None || output_err != .None || input_index < 0 || output_index < 0 {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation sampler: input accessor %d (%v), output accessor %d (%v), both must be given and at least 0", input_index, input_err, output_index, output_err)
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
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation sampler: interpolation %q (is a string: %v) is not LINEAR, STEP or CUBICSPLINE", interp_name, interp_ok)
	}

	times, _, time_comps, times_err := accessor_f32(doc, input_index)
	if times_err != .None || time_comps != 1 {
		if times != nil {
			delete(times, doc.allocator)
		}
		if times_err != .None {
			return {}, times_err
		}
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation sampler: input accessor %d has %d components, key times need 1", input_index, time_comps)
	}

	output, _, out_comps, out_read_err := accessor_f32(doc, output_index)
	if out_read_err != .None {
		delete(times, doc.allocator)
		return {}, out_read_err
	}
	return {times = times, output = output, components = out_comps, interpolation = interpolation},
		.None
}

@(private = "file")
parse_anim_channel :: proc(
	value: json.Value,
	samplers: []Sampler,
	node_count: int,
) -> (
	channel: Channel,
	err: asset.Error,
) {
	channel_obj, channel_ok := as_object(value)
	if !channel_ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel is not a JSON object")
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
	   sampler_index >= len(samplers) ||
	   node_index < 0 ||
	   node_index >= node_count ||
	   !has_path ||
	   !path_ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel: sampler %d (%v) of %d, target node %d (%v) of %d, path %q, all must be given and in range", sampler_index, sampler_err, len(samplers), node_index, node_err, node_count, path_name)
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
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel for node %d: path %q is not translation, rotation, scale or weights", node_index, path_name)
	}
	if path != .Weights && samplers[sampler_index].components != expected_comps {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel for node %d: %s needs %d components, sampler %d has %d", node_index, path_name, expected_comps, sampler_index, samplers[sampler_index].components)
	}

	// A cubic key has a value between two tangents.
	sampler := &samplers[sampler_index]
	elements := len(sampler.times) * (3 if sampler.interpolation == .CubicSpline else 1)
	if path == .Weights {
		// Single numbers, one after another for every morph target of a key.
		if len(sampler.output) < elements || len(sampler.output) % elements != 0 {
			return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel for node %d: sampler %d has %d weights, its %d keys need a multiple of %d", node_index, sampler_index, len(sampler.output), len(sampler.times), elements)
		}

		weights_per_key := len(sampler.output) / elements
		if sampler.weights_components != 0 && sampler.weights_components != weights_per_key {
			return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel for node %d: sampler %d already has %d weights per key, not %d", node_index, sampler_index, sampler.weights_components, weights_per_key)
		}
		sampler.weights_components = weights_per_key
	} else if len(sampler.output) < elements * expected_comps {
		return {}, asset.fail(.Gltf, .MalformedGltf, "animation channel for node %d: sampler %d has %d outputs, its %d keys need %d", node_index, sampler_index, len(sampler.output) / expected_comps, len(sampler.times), elements)
	}
	return {sampler = sampler_index, node = node_index, path = path}, .None
}

// The joints and inverse bind matrices of one skin.
@(private = "file")
build_skin_rig :: proc(
	doc: ^Doc,
	skins: json.Array,
	skin_index: int,
	node_count, max_weight_comps: int,
	allocator: runtime.Allocator,
) -> (
	rig: ^Skin_Rig,
	err: asset.Error,
) {
	skin, skin_err := object_at(skins, skin_index)
	if skin_err != .None {
		logs.debug(.Gltf, "in skin %d", skin_index)
		return nil, skin_err
	}

	joints_field, has_joints_field := field(skin, "joints")
	joint_values, joints_ok := as_array(joints_field)
	if !has_joints_field || !joints_ok || len(joint_values) == 0 {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"skin %d: joints is present: %v, is an array: %v, has %d entries, at least 1 is needed",
			skin_index,
			has_joints_field,
			joints_ok,
			len(joint_values),
		)
	}

	joint_nodes := make([]int, len(joint_values), allocator)
	for j in 0 ..< len(joint_values) {
		jn, jn_ok := gltf_int(joint_values[j])
		if !jn_ok || jn < 0 || jn >= node_count {
			delete(joint_nodes, allocator)
			return nil, asset.fail(
				.Gltf,
				.MalformedGltf,
				"skin %d: joint %d is %v, not a node index from 0 to %d",
				skin_index,
				j,
				joint_values[j],
				node_count - 1,
			)
		}
		joint_nodes[j] = jn
	}

	ibms := make([]vmath.Mat4, len(joint_nodes), allocator)
	for j in 0 ..< len(ibms) {
		ibms[j] = vmath.IDENTITY
	}

	ibm_index, ibm_err := int_field(skin, "inverseBindMatrices", -1)
	if ibm_err != .None {
		delete(joint_nodes, allocator)
		delete(ibms, allocator)
		logs.debug(.Gltf, "in the inverse bind matrices of skin %d", skin_index)
		return nil, ibm_err
	}
	if ibm_index >= 0 {
		ibm_values, ibm_count, ibm_read_err := accessor_mat4s(doc, ibm_index)
		if ibm_read_err != .None {
			delete(joint_nodes, allocator)
			delete(ibms, allocator)
			logs.debug(.Gltf, "in the inverse bind matrices of skin %d", skin_index)
			return nil, ibm_read_err
		}
		if ibm_count != len(joint_nodes) {
			delete(joint_nodes, allocator)
			delete(ibms, allocator)
			delete(ibm_values, doc.allocator)
			return nil, asset.fail(
				.Gltf,
				.MalformedGltf,
				"skin %d: accessor %d has %d inverse bind matrices for %d joints",
				skin_index,
				ibm_index,
				ibm_count,
				len(joint_values),
			)
		}

		delete(ibms, allocator)
		ibms = ibm_values
	}
	return new_rig(joint_nodes, ibms, node_count, max_weight_comps, allocator), .None
}

// A rig owning `joint_nodes` and `ibms`, with room to pose every node.
@(private = "file")
new_rig :: proc(
	joint_nodes: []int,
	ibms: []vmath.Mat4,
	node_count, max_weight_comps: int,
	allocator: runtime.Allocator,
) -> ^Skin_Rig {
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
	return rig
}

// Records which nodes any animation moves or morphs.
@(private = "file")
mark_animated_nodes :: proc(state: ^Build_State, parents: []int, anims: []Animation) {
	targeted := make([]bool, len(parents), context.temp_allocator)
	state.node_moves = make([]bool, len(parents), context.temp_allocator)
	state.node_morphs = make([]bool, len(parents), context.temp_allocator)
	for anim in anims {
		for channel in anim.channels {
			if channel.path == .Weights {
				state.node_morphs[channel.node] = true
			} else {
				targeted[channel.node] = true
			}
		}
	}
	for &moves, i in state.node_moves {
		node := i
		for depth := 0; node >= 0 && depth < 128 && !moves; depth += 1 {
			moves = targeted[node]
			node = parents[node]
		}
	}
}
