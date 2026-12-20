package gltf

import json "core:encoding/json"
import "src:assets"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is

@(private)
Morph_Result :: struct {
	count:                                                                             int,
	start:                                                                             int,
	normals_complete, tangents_complete, uvs_complete, uv1s_complete, colors_complete: bool,
	bind_pos, bind_norm, bind_tan, bind_uv, bind_uv1, bind_color:                      []f32,
}

// Applies morph-target deltas in place (slices share backing with the
// caller) and returns the bind-pose sources plus completeness flags.
@(private)
gltf_apply_morph_targets :: proc(
	state: ^Build_State,
	primitive: json.Object,
	morph_weights: []f32,
	vertex_count: int,
	positions, normals, tangents, uvs, uv1s, colors: []f32,
	has_uvs, has_uv1s, has_normals, has_tangents: bool,
	color_components: int,
) -> (
	result: Morph_Result,
	err: assets.Asset_Error,
) {
	doc := state.doc
	result.normals_complete = true
	result.tangents_complete = true
	result.uvs_complete = true
	result.uv1s_complete = true
	result.colors_complete = true
	result.bind_pos = positions
	result.bind_norm = normals
	result.bind_tan = tangents
	result.bind_uv = uvs
	result.bind_uv1 = uv1s
	result.bind_color = colors
	if len(morph_weights) > 0 {
		if targets_value, has_targets := gltf_field(primitive, "targets"); has_targets {
			targets, targets_ok := gltf_as_array(targets_value)
			if !targets_ok || len(targets) != len(morph_weights) {
				return {}, .MalformedGltf
			}

			result.count = len(targets)
			result.start = len(state.morph_pos_deltas)
			base_pos_copy := make([]f32, len(positions), context.temp_allocator)
			copy(base_pos_copy, positions)
			base_norm_copy := make([]f32, len(normals), context.temp_allocator)
			copy(base_norm_copy, normals)
			base_tan_copy := make([]f32, len(tangents), context.temp_allocator)
			copy(base_tan_copy, tangents)
			base_uv_copy := make([]f32, len(uvs), context.temp_allocator)
			copy(base_uv_copy, uvs)
			base_uv1_copy := make([]f32, len(uv1s), context.temp_allocator)
			copy(base_uv1_copy, uv1s)
			base_color_copy := make([]f32, len(colors), context.temp_allocator)
			copy(base_color_copy, colors)

			result.bind_pos = base_pos_copy
			result.bind_norm = base_norm_copy
			result.bind_tan = base_tan_copy
			result.bind_uv = base_uv_copy
			result.bind_uv1 = base_uv1_copy
			result.bind_color = base_color_copy
			for ti in 0 ..< len(targets) {
				target, target_ok := gltf_as_object(targets[ti])
				if !target_ok {
					return {}, .MalformedGltf
				}

				weight := morph_weights[ti]
				pvals, p_present, perr := gltf_read_morph_delta_vals(
					state,
					target,
					"POSITION",
					vertex_count,
					3,
				)
				if perr != .None {
					return {}, perr
				}
				if weight != 0 && p_present {
					for i in 0 ..< len(positions) {
						positions[i] += weight * pvals[i]
					}
				}
				if p_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_pos_deltas,
							vmath.Vec3{pvals[v * 3], pvals[v * 3 + 1], pvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_pos_deltas, vmath.Vec3{})
					}
				}
				if p_present {
					delete(pvals, doc.allocator)
				}

				nvals, n_present, nerr := gltf_read_morph_delta_vals(
					state,
					target,
					"NORMAL",
					vertex_count,
					3,
				)
				if nerr != .None {
					return {}, nerr
				}
				if !n_present || !has_normals {
					result.normals_complete = false
				}
				if weight != 0 && has_normals && n_present {
					for i in 0 ..< len(normals) {
						normals[i] += weight * nvals[i]
					}
				}
				if n_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_norm_deltas,
							vmath.Vec3{nvals[v * 3], nvals[v * 3 + 1], nvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_norm_deltas, vmath.Vec3{})
					}
				}
				if n_present {
					delete(nvals, doc.allocator)
				}

				tvals, t_present, terr := gltf_read_morph_delta_vals(
					state,
					target,
					"TANGENT",
					vertex_count,
					3,
				)
				if terr != .None {
					return {}, terr
				}
				if !t_present || !has_tangents {
					result.tangents_complete = false
				}
				if weight != 0 && has_tangents && t_present {
					for v in 0 ..< vertex_count {
						for c in 0 ..< 3 {
							tangents[v * 4 + c] += weight * tvals[v * 3 + c]
						}
					}
				}
				if t_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_tan_deltas,
							vmath.Vec3{tvals[v * 3], tvals[v * 3 + 1], tvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_tan_deltas, vmath.Vec3{})
					}
				}
				if t_present {
					delete(tvals, doc.allocator)
				}

				uvals, u_present, uerr := gltf_read_morph_delta_vals(
					state,
					target,
					"TEXCOORD_0",
					vertex_count,
					2,
				)
				if uerr != .None {
					return {}, uerr
				}
				if !u_present || !has_uvs {
					result.uvs_complete = false
				}
				if weight != 0 && has_uvs && u_present {
					for i in 0 ..< len(uvs) {
						uvs[i] += weight * uvals[i]
					}
				}
				if u_present {
					for v in 0 ..< vertex_count {
						append(&state.morph_uv_deltas, vmath.Vec2{uvals[v * 2], uvals[v * 2 + 1]})
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_uv_deltas, vmath.Vec2{})
					}
				}
				if u_present {
					delete(uvals, doc.allocator)
				}

				u1vals, u1_present, u1err := gltf_read_morph_delta_vals(
					state,
					target,
					"TEXCOORD_1",
					vertex_count,
					2,
				)
				if u1err != .None {
					return {}, u1err
				}
				if !u1_present || !has_uv1s {
					result.uv1s_complete = false
				}
				if weight != 0 && has_uv1s && u1_present {
					for i in 0 ..< len(uv1s) {
						uv1s[i] += weight * u1vals[i]
					}
				}
				if u1_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_uv1_deltas,
							vmath.Vec2{u1vals[v * 2], u1vals[v * 2 + 1]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_uv1_deltas, vmath.Vec2{})
					}
				}
				if u1_present {
					delete(u1vals, doc.allocator)
				}

				c_present := false
				cvals: []f32
				if colors != nil {
					cv, present, cerr := gltf_read_morph_delta_vals(
						state,
						target,
						"COLOR_0",
						vertex_count,
						color_components,
					)
					if cerr != .None {
						return {}, cerr
					}

					cvals = cv
					c_present = present
					if !c_present {
						result.colors_complete = false
					}
				} else {
					result.colors_complete = false
				}
				if weight != 0 && colors != nil && c_present {
					for v in 0 ..< vertex_count {
						for c in 0 ..< color_components {
							colors[v * color_components + c] +=
								weight * cvals[v * color_components + c]
						}
					}
				}
				for v in 0 ..< vertex_count {
					dc := vmath.Vec4{}
					if c_present {
						for c in 0 ..< color_components {
							dc[c] = cvals[v * color_components + c]
						}
					}
					append(&state.morph_color_deltas, dc)
				}
				if c_present {
					delete(cvals, doc.allocator)
				}
			}
		}
	}

	return result, .None
}
