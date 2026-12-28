package gltf

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is

import "core:encoding/json"
import "src:asset"
import "src:logs"
import "src:vmath"

@(private)
Morph_Result :: struct {
	count:                                                                             int,
	start:                                                                             int,
	normals_complete, tangents_complete, uvs_complete, uv1s_complete, colors_complete: bool,
	bind_pos, bind_norm, bind_tan, bind_uv, bind_uv1, bind_color:                      []f32,
}

// Reads one delta accessor of a morph target, adds it to `base` by `weight`
// and appends it (zeros if absent). `base` is nil when the primitive lacks the
// attribute. Returns whether the delta completes it.
@(private = "file")
morph_attribute :: proc(
	state: ^Build_State,
	target: json.Object,
	key: string,
	vertex_count, comps: int,
	base: []f32,
	base_stride: int,
	weight: f32,
	deltas: ^[dynamic]$T,
) -> (
	complete: bool,
	err: asset.Error,
) {
	vals, present := read_morph_delta_vals(state, target, key, vertex_count, comps) or_return
	if weight != 0 && base != nil && present {
		for v in 0 ..< vertex_count {
			for c in 0 ..< comps {
				base[v * base_stride + c] += weight * vals[v * comps + c]
			}
		}
	}
	for v in 0 ..< vertex_count {
		delta: T
		if present {
			for c in 0 ..< comps {
				delta[c] = vals[v * comps + c]
			}
		}
		append(deltas, delta)
	}
	if present {
		delete(vals, state.doc.allocator)
	}
	return present && base != nil, .None
}

// Applies morph-target deltas in place (slices share backing with the
// caller) and returns the bind-pose sources plus completeness flags.
@(private)
apply_morph_targets :: proc(
	state: ^Build_State,
	primitive: json.Object,
	morph_weights: []f32,
	vertex_count: int,
	positions: []f32,
	attrs: ^Prim_Attributes,
) -> (
	result: Morph_Result,
	err: asset.Error,
) {
	normals, tangents := attrs.normals, attrs.tangents
	uvs, uv1s, colors := attrs.uvs, attrs.uv1s, attrs.colors
	has_uvs, has_uv1s := attrs.has_uvs, attrs.has_uv1s
	has_normals, has_tangents := attrs.has_normals, attrs.has_tangents
	color_components := attrs.color_components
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
		if targets_value, has_targets := field(primitive, "targets"); has_targets {
			targets, targets_ok := as_array(targets_value)
			if !targets_ok || len(targets) != len(morph_weights) {
				return {}, asset.fail(.Gltf, .MalformedGltf, "morph targets is an array: %v, with %d targets for %d weights, the counts must match", targets_ok, len(targets), len(morph_weights))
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
				defer if err != .None {
					logs.debug(.Gltf, "in morph target %d", ti)
				}
				target, target_ok := as_object(targets[ti])
				if !target_ok {
					return {}, asset.fail(.Gltf, .MalformedGltf, "morph target %d is not a JSON object", ti)
				}

				weight := morph_weights[ti]
				morph_attribute(
					state,
					target,
					"POSITION",
					vertex_count,
					3,
					positions,
					3,
					weight,
					&state.morph_pos_deltas,
				) or_return
				result.normals_complete &= morph_attribute(
					state,
					target,
					"NORMAL",
					vertex_count,
					3,
					normals if has_normals else nil,
					3,
					weight,
					&state.morph_norm_deltas,
				) or_return
				result.tangents_complete &= morph_attribute(
					state,
					target,
					"TANGENT",
					vertex_count,
					3,
					tangents if has_tangents else nil,
					4,
					weight,
					&state.morph_tan_deltas,
				) or_return
				result.uvs_complete &= morph_attribute(
					state,
					target,
					"TEXCOORD_0",
					vertex_count,
					2,
					uvs if has_uvs else nil,
					2,
					weight,
					&state.morph_uv_deltas,
				) or_return
				result.uv1s_complete &= morph_attribute(
					state,
					target,
					"TEXCOORD_1",
					vertex_count,
					2,
					uv1s if has_uv1s else nil,
					2,
					weight,
					&state.morph_uv1_deltas,
				) or_return
				// COLOR_0 deltas of a primitive without colors are not read.
				if colors == nil {
					if _, has_deltas := field(target, "COLOR_0"); has_deltas {
						logs.warn(
							.Gltf,
							"morph target %d: COLOR_0 ignored, the primitive has no vertex colors",
							ti,
						)
					}
					result.colors_complete = false
					for _ in 0 ..< vertex_count {
						append(&state.morph_color_deltas, vmath.Vec4{})
					}
					continue
				}
				result.colors_complete &= morph_attribute(
					state,
					target,
					"COLOR_0",
					vertex_count,
					color_components,
					colors,
					color_components,
					weight,
					&state.morph_color_deltas,
				) or_return
			}
		}
	}
	if result.count > 0 {
		logs.debug(.Gltf, "%d morph targets over %d vertices", result.count, vertex_count)
	}
	return result, .None
}
