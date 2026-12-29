package gltf

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is

import "core:encoding/json"
import "src:asset"
import "src:logs"
import "src:vmath"

@(private)
Morph_Result :: struct {
	count:                                  int,
	start:                                  int,
	morphed:                                Vertex_Attributes,
	bind_pos, bind_norm, bind_tan, bind_uv, bind_uv1, bind_color: []f32,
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
	allocator := context.allocator,
) -> (
	complete: bool,
	err: asset.Error,
) {
	vals, present := read_morph_delta_vals(state, target, key, vertex_count, comps, allocator) or_return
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
		delete(vals, allocator)
	}
	return present && base != nil, .None
}

@(private = "file")
copy_f32s :: proc(src: []f32) -> []f32 {
	out := make([]f32, len(src), context.temp_allocator)
	copy(out, src)
	return out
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
	allocator := context.allocator,
) -> (
	result: Morph_Result,
	err: asset.Error,
) {
	normals, tangents := attrs.normals, attrs.tangents
	uvs, uv1s, colors := attrs.uvs, attrs.uv1s, attrs.colors
	has_uvs := .Uv0 in attrs.authored
	has_uv1s := .Uv1 in attrs.authored
	has_normals := .Normal in attrs.authored
	has_tangents := .Tangent in attrs.authored
	color_components := attrs.color_components
	result.morphed = {.Normal, .Tangent, .Uv0, .Uv1, .Color}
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
			base_pos_copy := copy_f32s(positions)
			base_norm_copy := copy_f32s(normals)
			base_tan_copy := copy_f32s(tangents)
			base_uv_copy := copy_f32s(uvs)
			base_uv1_copy := copy_f32s(uv1s)
			base_color_copy := copy_f32s(colors)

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
					&state.morph_pos_deltas, allocator,
				) or_return
				if !(morph_attribute(
					state,
					target,
					"NORMAL",
					vertex_count,
					3,
					normals if has_normals else nil,
					3,
					weight,
					&state.morph_norm_deltas, allocator,
				) or_return) {
					result.morphed -= {.Normal}
				}
				if !(morph_attribute(
					state,
					target,
					"TANGENT",
					vertex_count,
					3,
					tangents if has_tangents else nil,
					4,
					weight,
					&state.morph_tan_deltas, allocator,
				) or_return) {
					result.morphed -= {.Tangent}
				}
				if !(morph_attribute(
					state,
					target,
					"TEXCOORD_0",
					vertex_count,
					2,
					uvs if has_uvs else nil,
					2,
					weight,
					&state.morph_uv_deltas, allocator,
				) or_return) {
					result.morphed -= {.Uv0}
				}
				if !(morph_attribute(
					state,
					target,
					"TEXCOORD_1",
					vertex_count,
					2,
					uv1s if has_uv1s else nil,
					2,
					weight,
					&state.morph_uv1_deltas, allocator,
				) or_return) {
					result.morphed -= {.Uv1}
				}
				// COLOR_0 deltas of a primitive without colors are not read.
				if colors == nil {
					if _, has_deltas := field(target, "COLOR_0"); has_deltas {
						logs.warn(
							.Gltf,
							"morph target %d: COLOR_0 ignored, the primitive has no vertex colors",
							ti,
						)
					}
					result.morphed -= {.Color}
					for _ in 0 ..< vertex_count {
						append(&state.morph_color_deltas, vmath.Vec4{})
					}
					continue
				}
				if !(morph_attribute(state, target, "COLOR_0", vertex_count, color_components, colors, color_components, weight, &state.morph_color_deltas, allocator) or_return) {
					result.morphed -= {.Color}
				}
			}
		}
	}
	if result.count > 0 {
		logs.debug(.Gltf, "%d morph targets over %d vertices", result.count, vertex_count)
	}
	return result, .None
}
