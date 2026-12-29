package gltf

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is

import "base:runtime"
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

// Reads one delta accessor of a morph target and adds it to `base` by
// `weight`. `base` is nil when the primitive lacks the attribute. Returns
// whether the delta completes the attribute; the caller deletes the values
// and appends the deltas.
@(private = "file")
morph_read :: proc(
	state: ^Build_State,
	target: json.Object,
	key: string,
	vertex_count, comps: int,
	base: []f32,
	base_stride: int,
	weight: f32,
	allocator: runtime.Allocator,
) -> (
	vals: []f32,
	present: bool,
	complete: bool,
	err: asset.Error,
) {
	vals, present, err = read_morph_delta_vals(state, target, key, vertex_count, comps, allocator)
	if err != .None {
		return nil, false, false, err
	}
	if weight != 0 && base != nil && present {
		for v in 0 ..< vertex_count {
			for c in 0 ..< comps {
				base[v * base_stride + c] += weight * vals[v * comps + c]
			}
		}
	}
	return vals, present, present && base != nil, .None
}

@(private = "file")
morph_delta3 :: proc(vals: []f32, present: bool, vertex: int) -> vmath.Vec3 {
	delta: vmath.Vec3
	if present {
		for c in 0 ..< 3 {
			delta[c] = vals[vertex * 3 + c]
		}
	}
	return delta
}

@(private = "file")
morph_delta2 :: proc(vals: []f32, present: bool, vertex: int) -> vmath.Vec2 {
	delta: vmath.Vec2
	if present {
		for c in 0 ..< 2 {
			delta[c] = vals[vertex * 2 + c]
		}
	}
	return delta
}

@(private = "file")
morph_delta4 :: proc(vals: []f32, present: bool, vertex, comps: int) -> vmath.Vec4 {
	delta: vmath.Vec4
	if present {
		for c in 0 ..< comps {
			delta[c] = vals[vertex * comps + c]
		}
	}
	return delta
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
			result.start = len(state.morph)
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
				pos_vals, pos_present, _, read_err := morph_read(state, target, "POSITION", vertex_count, 3, positions, 3, weight, allocator)
				if read_err != .None {
					return {}, read_err
				}
				defer if pos_vals != nil { delete(pos_vals, allocator) }
				norm_vals, norm_present, norm_complete, norm_err := morph_read(state, target, "NORMAL", vertex_count, 3, normals if has_normals else nil, 3, weight, allocator)
				if norm_err != .None {
					return {}, norm_err
				}
				defer if norm_vals != nil { delete(norm_vals, allocator) }
				tan_vals, tan_present, tan_complete, tan_err := morph_read(state, target, "TANGENT", vertex_count, 3, tangents if has_tangents else nil, 4, weight, allocator)
				if tan_err != .None {
					return {}, tan_err
				}
				defer if tan_vals != nil { delete(tan_vals, allocator) }
				uv_vals, uv_present, uv_complete, uv_err := morph_read(state, target, "TEXCOORD_0", vertex_count, 2, uvs if has_uvs else nil, 2, weight, allocator)
				if uv_err != .None {
					return {}, uv_err
				}
				defer if uv_vals != nil { delete(uv_vals, allocator) }
				uv1_vals, uv1_present, uv1_complete, uv1_err := morph_read(state, target, "TEXCOORD_1", vertex_count, 2, uv1s if has_uv1s else nil, 2, weight, allocator)
				if uv1_err != .None {
					return {}, uv1_err
				}
				defer if uv1_vals != nil { delete(uv1_vals, allocator) }
				if !norm_complete {
					result.morphed -= {.Normal}
				}
				if !tan_complete {
					result.morphed -= {.Tangent}
				}
				if !uv_complete {
					result.morphed -= {.Uv0}
				}
				if !uv1_complete {
					result.morphed -= {.Uv1}
				}

				// COLOR_0 deltas of a primitive without colors are not read.
				color_vals: []f32
				color_present := false
				if colors == nil {
					if _, has_deltas := field(target, "COLOR_0"); has_deltas {
						logs.warn(
							.Gltf,
							"morph target %d: COLOR_0 ignored, the primitive has no vertex colors",
							ti,
						)
					}
					result.morphed -= {.Color}
				} else {
					color_complete: bool
					color_vals, color_present, color_complete, read_err = morph_read(state, target, "COLOR_0", vertex_count, color_components, colors, color_components, weight, allocator)
					if read_err != .None {
						return {}, read_err
					}
					defer if color_vals != nil { delete(color_vals, allocator) }
					if !color_complete {
						result.morphed -= {.Color}
					}
				}
				for v in 0 ..< vertex_count {
					append_soa(
						&state.morph,
						Morph_Delta {
							position = morph_delta3(pos_vals, pos_present, v),
							normal = morph_delta3(norm_vals, norm_present, v),
							tangent = morph_delta3(tan_vals, tan_present, v),
							uv0 = morph_delta2(uv_vals, uv_present, v),
							uv1 = morph_delta2(uv1_vals, uv1_present, v),
							color = morph_delta4(color_vals, color_present, v, color_components),
						},
					)
				}
			}
		}
	}
	if result.count > 0 {
		logs.debug(.Gltf, "%d morph targets over %d vertices", result.count, vertex_count)
	}
	return result, .None
}
