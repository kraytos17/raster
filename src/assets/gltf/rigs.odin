package gltf

import "base:runtime"
import json "core:encoding/json"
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

// Builds one Skin_Rig per skin, one without joints for moving nodes if anything
// is animated, and the hierarchy/rest/animation arrays they share.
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

	state.rigs = make([]^Skin_Rig, len(skins) + (1 if has_anim else 0), allocator)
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
	if has_anim {
		state.node_rig = len(skins)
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
		state.rigs[state.node_rig] = rig
	}
	mark_animated_nodes(state, parents, anims)
	if len(state.rigs) == 0 {
		rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
		return .None
	}

	shared := new(Rig_Shared, allocator)
	shared^ = {
		parents    = parents,
		rest_t     = rest_t,
		rest_r     = rest_r,
		rest_s     = rest_s,
		rest_local = rest_local,
		anims      = anims,
		has_anim   = has_anim,
		refs       = len(state.rigs),
	}
	for rig in state.rigs {
		rig.shared = shared
	}
	return .None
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
