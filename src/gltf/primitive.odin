package gltf

import "base:runtime"
import "core:encoding/json"
import vmem "core:mem/virtual"
import "core:math"
import "src:asset"
import "src:logs"
import "src:mesh"
import "src:vmath"

// glTF primitive "mode" values 0 to 6.
@(private)
Primitive_Mode :: enum u8 {
	Points,
	Lines,
	Line_Loop,
	Line_Strip,
	Triangles,
	Triangle_Strip,
	Triangle_Fan,
}

@(private)
Skin_Data :: struct {
	matrices: []vmath.Mat4,
	joints:   []u32,
	weights:  []f32,
}

// Static skinning: per-joint skin matrices (joint world x IBM) come from
// the built rigs; the mesh-node world transform does not apply.
@(private)
build_skin_data :: proc(
	state: ^Build_State,
	attributes: json.Object,
	skin_index: int,
	vertex_count: int,
	allocator: runtime.Allocator,
) -> (
	skin: Skin_Data,
	err: asset.Error,
) {
	doc := state.doc
	joints_index, joints_err := int_field(attributes, "JOINTS_0", -1)
	if joints_err != .None {
		return {}, joints_err
	}

	weights_index, weights_err := int_field(attributes, "WEIGHTS_0", -1)
	if weights_err != .None {
		return {}, weights_err
	}
	if (joints_index >= 0) != (weights_index >= 0) {
		return {}, asset.fail(
			.Gltf,
			.MalformedGltf,
			"JOINTS_0 is accessor %d and WEIGHTS_0 is accessor %d (-1 is missing), a primitive needs both or neither",
			joints_index,
			weights_index,
		)
	}
	if _, has_more_joints := field(attributes, "JOINTS_1"); has_more_joints {
		logs.warn(
			.Gltf,
			"primitive has JOINTS_1, but only the 4 joints per vertex of JOINTS_0 are used",
		)
	}
	if joints_index >= 0 {
		if skin_index < 0 {
			return {}, asset.fail(
				.Gltf,
				.MalformedGltf,
				"primitive has JOINTS_0 (accessor %d) but the skin of its node is %d, must be 0 or more (-1 is missing)",
				joints_index,
				skin_index,
			)
		}
		if skin_index >= state.skin_count {
			skins, skins_err := array_field(doc.root, "skins")
			if skins_err != .None {
				return {}, skins_err
			}
			_, obj_err := object_at(skins, skin_index)
			return {}, obj_err
		}

		rig := state.rigs[skin_index]
		skin.matrices = make([]vmath.Mat4, len(rig.joint_nodes), allocator)
		for j in 0 ..< len(rig.joint_nodes) {
			skin.matrices[j] = vmath.mul_mat_mat(state.node_worlds[rig.joint_nodes[j]], rig.ibms[j])
		}

		jv, jc, j_read_err := accessor_joints(doc, joints_index, allocator)
		if j_read_err != .None || jc != vertex_count {
			delete(skin.matrices, allocator)
			if jv != nil {
				delete(jv, allocator)
			}
			if j_read_err != .None {
				logs.debug(.Gltf, "in attribute JOINTS_0, accessor %d", joints_index)
				return {}, j_read_err
			}
			return {}, asset.fail(
				.Gltf,
				.MalformedGltf,
				"attribute JOINTS_0: accessor %d has %d elements, must match the %d of POSITION",
				joints_index,
				jc,
				vertex_count,
			)
		}
		skin.joints = jv

		wv, wc, w_comps, w_read_err := accessor_f32(doc, weights_index, false, allocator)
		if w_read_err != .None || w_comps != 4 || wc != vertex_count {
			delete(skin.matrices, allocator)
			delete(skin.joints, allocator)
			if wv != nil {
				delete(wv, allocator)
			}
			if w_read_err != .None {
				logs.debug(.Gltf, "in attribute WEIGHTS_0, accessor %d", weights_index)
				return {}, w_read_err
			}
			return {}, asset.fail(
				.Gltf,
				.MalformedGltf,
				"attribute WEIGHTS_0: accessor %d has %d elements of %d components, must be %d elements of 4",
				weights_index,
				wc,
				w_comps,
				vertex_count,
			)
		}
		skin.weights = wv
	} else if skin_index >= 0 {
		logs.info(
			.Gltf,
			"node has skin %d but its primitive has no JOINTS_0, drawing it without the skin",
			skin_index,
		)
	}
	return skin, .None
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
	authored:         Vertex_Attributes,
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
skin_blend_transform :: proc(
	ctx: ^Prim_Vertex_Ctx,
	vertex: int,
) -> (
	transform: vmath.Mat4,
	skin_weights: [4]f32,
	err: asset.Error,
) {
	sum: f32
	for c in 0 ..< 4 {
		sum += ctx.weight_values[vertex * 4 + c]
	}
	if !(sum > 0) || sum > 1e30 {
		return {}, {}, asset.fail(.Gltf, .MalformedGltf, "vertex %d: its joint weights add up to %v, must be above 0 and at most 1e30", vertex, sum)
	}

	blended: vmath.Mat4
	for c in 0 ..< 4 {
		joint := ctx.joint_values[vertex * 4 + c]
		if int(joint) >= len(ctx.skin_mats) {
			return {}, {}, asset.fail(.Gltf, .MalformedGltf, "vertex %d: JOINTS_0 component %d is joint %d, must be below the %d joints of the skin", vertex, c, joint, len(ctx.skin_mats))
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
	return blended, skin_weights, .None
}

@(private)
append_primitive_vertices :: proc(ctx: ^Prim_Vertex_Ctx) -> asset.Error {
	state := ctx.state
	for vertex in 0 ..< ctx.vertex_count {
		src := vertex * 3
		transform := ctx.world
		skin_weights: [4]f32
		if ctx.skin_mats != nil {
			blended, weights, blend_err := skin_blend_transform(ctx, vertex)
			if blend_err != .None {
				return blend_err
			}
			transform, skin_weights = blended, weights
		}

		p := vmath.mul_mat_vec(
			transform,
			{ctx.positions[src], ctx.positions[src + 1], ctx.positions[src + 2], 1},
		)
		append(&state.mesh.positions, vmath.Vec3{p.x, p.y, p.z})
		if .Uv0 in ctx.authored {
			append(&state.mesh.uvs, vmath.Vec2{ctx.uvs[vertex * 2], ctx.uvs[vertex * 2 + 1]})
			append(
				&state.bind_uvs,
				vmath.Vec2{ctx.bind_uv_src[vertex * 2], ctx.bind_uv_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uvs, vmath.Vec2{0, 0})
			append(&state.bind_uvs, vmath.Vec2{0, 0})
		}
		if .Uv1 in ctx.authored {
			append(&state.mesh.uv1s, vmath.Vec2{ctx.uv1s[vertex * 2], ctx.uv1s[vertex * 2 + 1]})
			append(
				&state.bind_uv1s,
				vmath.Vec2{ctx.bind_uv1_src[vertex * 2], ctx.bind_uv1_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uv1s, vmath.Vec2{0, 0})
			append(&state.bind_uv1s, vmath.Vec2{0, 0})
		}
		if .Normal in ctx.authored {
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
		if .Tangent in ctx.authored {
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
		if .Normal in ctx.authored {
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
		if .Tangent in ctx.authored {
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
	err: asset.Error,
) {
	variant_count := state.doc.variant_count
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
				return nil, asset.fail(
					.Gltf,
					.MalformedGltf,
					"primitive \"extensions\" is not an object (file declares %d material variants)",
					variant_count,
				)
			}
			if prim_pl_value, has_prim_pl := field(prim_ext_obj, "KHR_materials_variants");
			   has_prim_pl {
				prim_pl_obj, prim_pl_ok := as_object(prim_pl_value)
				if !prim_pl_ok {
					return nil, asset.fail(
						.Gltf,
						.MalformedGltf,
						"primitive KHR_materials_variants is not an object (file declares %d material variants)",
						variant_count,
					)
				}
				if mappings_value, has_mappings := field(prim_pl_obj, "mappings"); has_mappings {
					mappings, mappings_ok := as_array(mappings_value)
					if !mappings_ok {
						return nil, asset.fail(
							.Gltf,
							.MalformedGltf,
							"primitive KHR_materials_variants: \"mappings\" is not an array (file declares %d material variants)",
							variant_count,
						)
					}
					for mapping_value in mappings {
						mapping, mapping_ok := as_object(mapping_value)
						if !mapping_ok {
							return nil, asset.fail(
								.Gltf,
								.MalformedGltf,
								"primitive KHR_materials_variants: one of its %d mappings is not an object",
								len(mappings),
							)
						}

						mat_idx, mat_idx_err := int_field(mapping, "material", -1)
						if mat_idx_err != .None {
							return nil, mat_idx_err
						}

						indices := array_field(mapping, "variants") or_return
						if mat_idx < 0 || mat_idx >= materials_count || len(indices) == 0 {
							return nil, asset.fail(
								.Gltf,
								.MalformedGltf,
								"variant mapping: material %d must be 0 or more and below %d, and its %d variants must be at least 1",
								mat_idx,
								materials_count,
								len(indices),
							)
						}
						// One material may stand for several variants, but each
						// variant has at most one.
						for value in indices {
							var_idx, is_int := gltf_int(value)
							if !is_int ||
							   var_idx < 0 ||
							   var_idx >= variant_count ||
							   variant_materials[var_idx] >= 0 {
								return nil, asset.fail(
									.Gltf,
									.MalformedGltf,
									"variant mapping of material %d: variant %v must be a whole number of 0 or more, below %d and mapped only once",
									mat_idx,
									value,
									variant_count,
								)
							}
							variant_materials[var_idx] = mat_idx
						}
					}
				}
			}
		}
	}
	return variant_materials, .None
}

@(private)
Prim_Attributes :: struct {
	normals:          []f32,
	uvs:              []f32,
	uv1s:             []f32,
	tangents:         []f32,
	colors:           []f32,
	color_components: int,
	authored:         Vertex_Attributes,
}

@(private)
fetch_optional_attributes :: proc(
	state: ^Build_State,
	attributes: json.Object,
	vertex_count: int,
	allocator: runtime.Allocator,
) -> (
	attrs: Prim_Attributes,
	err: asset.Error,
) {
	doc := state.doc
	normals, has_normals, normals_err := accessor_optional(state, attributes, "NORMAL", 3, false, allocator)
	if normals_err != .None {
		if has_normals { delete(normals, allocator) }
		return {}, normals_err
	}

	uvs, has_uvs, uvs_err := accessor_optional(state, attributes, "TEXCOORD_0", 2, true, allocator)
	if uvs_err != .None {
		if has_normals { delete(normals, allocator) }
		if has_uvs { delete(uvs, allocator) }
		return {}, uvs_err
	}

	uv1s, has_uv1s, uv1s_err := accessor_optional(state, attributes, "TEXCOORD_1", 2, true, allocator)
	if uv1s_err != .None {
		if has_normals { delete(normals, allocator) }
		if has_uvs { delete(uvs, allocator) }
		if has_uv1s { delete(uv1s, doc.allocator) }
		return {}, uv1s_err
	}

	tangents, has_tangents, tangents_err := accessor_optional(state, attributes, "TANGENT", 4, false, allocator)
	if tangents_err != .None {
		if has_normals { delete(normals, allocator) }
		if has_uvs { delete(uvs, allocator) }
		if has_uv1s { delete(uv1s, doc.allocator) }
		if has_tangents { delete(tangents, allocator) }
		return {}, tangents_err
	}
	if _, has_uv2s := field(attributes, "TEXCOORD_2"); has_uv2s {
		logs.info(.Gltf, "primitive has TEXCOORD_2, but only TEXCOORD_0 and TEXCOORD_1 are read")
	}

	colors: []f32
	color_components := 0
	{
		color_index, color_index_err := int_field(attributes, "COLOR_0", -1)
		if color_index_err != .None {
			if has_normals { delete(normals, allocator) }
			if has_uvs { delete(uvs, allocator) }
			if has_uv1s { delete(uv1s, doc.allocator) }
			if has_tangents { delete(tangents, allocator) }
			return {}, color_index_err
		}
		if color_index >= 0 {
			color_vals, color_count, comps, acc_err := accessor_f32(doc, color_index, false, allocator)
			if acc_err != .None {
				logs.debug(.Gltf, "in attribute COLOR_0, accessor %d", color_index)
				if has_normals { delete(normals, allocator) }
				if has_uvs { delete(uvs, allocator) }
				if has_uv1s { delete(uv1s, doc.allocator) }
				if has_tangents { delete(tangents, allocator) }
				return {}, acc_err
			}
			if (comps != 3 && comps != 4) || color_count != vertex_count {
				delete(color_vals, allocator)
				if has_normals { delete(normals, allocator) }
				if has_uvs { delete(uvs, allocator) }
				if has_uv1s { delete(uv1s, doc.allocator) }
				if has_tangents { delete(tangents, allocator) }
				return {}, asset.fail(.Gltf, .MalformedGltf, "attribute COLOR_0: accessor %d has %d elements of %d components, must be %d elements of 3 or 4", color_index, color_count, comps, vertex_count)
			}

			colors = color_vals
			color_components = comps
		}
	}
	attrs = Prim_Attributes {
		normals          = normals,
		uvs              = uvs,
		uv1s             = uv1s,
		tangents         = tangents,
		colors           = colors,
		color_components = color_components,
	}
	if has_normals {
		attrs.authored += {.Normal}
	}
	if has_uvs {
		attrs.authored += {.Uv0}
	}
	if has_uv1s {
		attrs.authored += {.Uv1}
	}
	if has_tangents {
		attrs.authored += {.Tangent}
	}
	if colors != nil {
		attrs.authored += {.Color}
	}
	return attrs, .None
}

// An animation whose weights are not one per morph target is not played.
@(private = "file")
warn_unusable_weights :: proc(state: ^Build_State, node_index, targets: int) {
	if targets == 0 || len(state.rigs) == 0 {
		return
	}
	for anim, i in state.rigs[0].anims {
		for channel in anim.channels {
			weights := anim.samplers[channel.sampler].components
			if channel.path == .Weights && channel.node == node_index && weights != targets {
				logs.warn(
					.Gltf,
					"animation %d has %d weights a key for the %d morph targets of node %d, it is not played",
					i,
					weights,
					targets,
					node_index,
				)
			}
		}
	}
}

append_primitive :: proc(
	state: ^Build_State,
	primitive: json.Object,
	world: vmath.Mat4,
	skin_index: int,
	node_index: int,
	morph_weights: []f32,
) -> asset.Error {
	doc := state.doc
	temp := vmem.arena_temp_begin(&doc.arena)
	defer vmem.arena_temp_end(temp)
	scratch := vmem.arena_allocator(&doc.arena)
	prim_mode := Primitive_Mode.Triangles
	if mode_value, present := field(primitive, "mode"); present {
		mode, mode_ok := gltf_int(mode_value)
		if !mode_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: primitive mode is %v, must be a whole number from 0 to 6",
				node_index,
				mode_value,
			)
		}
		if mode < 0 || mode > 6 {
			return asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"node %d: primitive mode %d is not one of 0 to 6",
				node_index,
				mode,
			)
		}
		prim_mode = Primitive_Mode(mode)
	}

	attributes_value, has_attributes := field(primitive, "attributes")
	if !has_attributes {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d: primitive has no \"attributes\", needs at least POSITION",
			node_index,
		)
	}

	attributes, attrs_ok := as_object(attributes_value)
	if !attrs_ok {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d: primitive \"attributes\" is not an object",
			node_index,
		)
	}

	pos_index, pos_ok := int_field(attributes, "POSITION", -1)
	if pos_ok != .None || pos_index < 0 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"node %d: POSITION must name an accessor of 0 or more, found %d (-1 is missing), read result %v",
			node_index,
			pos_index,
			pos_ok,
		)
	}

	positions, vertex_count, pos_components, pos_err := accessor_f32(doc, pos_index, true, scratch)
	if pos_err != .None {
		logs.debug(.Gltf, "in attribute POSITION, accessor %d", pos_index)
		return pos_err
	}

	if pos_components != 3 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute POSITION: accessor %d has %d components per element, must be 3",
			pos_index,
			pos_components,
		)
	}

	attrs, attrs_err := fetch_optional_attributes(state, attributes, vertex_count, scratch)
	if attrs_err != .None {
		return attrs_err
	}
	skin_data, skin_err := build_skin_data(state, attributes, skin_index, vertex_count, scratch)
	if skin_err != .None {
		return skin_err
	}
	skin_mats, joint_values, weight_values := skin_data.matrices, skin_data.joints, skin_data.weights
	if .Normal in attrs.authored && len(attrs.normals) != vertex_count * 3 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute NORMAL has %d elements, must match the %d of POSITION (accessor %d)",
			len(attrs.normals) / 3,
			vertex_count,
			pos_index,
		)
	}
	if .Uv0 in attrs.authored && len(attrs.uvs) != vertex_count * 2 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute TEXCOORD_0 has %d elements, must match the %d of POSITION (accessor %d)",
			len(attrs.uvs) / 2,
			vertex_count,
			pos_index,
		)
	}
	if .Uv1 in attrs.authored && len(attrs.uv1s) != vertex_count * 2 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute TEXCOORD_1 has %d elements, must match the %d of POSITION (accessor %d)",
			len(attrs.uv1s) / 2,
			vertex_count,
			pos_index,
		)
	}
	if .Tangent in attrs.authored && len(attrs.tangents) != vertex_count * 4 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute TANGENT has %d elements, must match the %d of POSITION (accessor %d)",
			len(attrs.tangents) / 4,
			vertex_count,
			pos_index,
		)
	}

	// Morph targets: static application into the raw attributes, plus
	// unmorphed base snapshots (bind appends read these) and per-target
	// delta storage for weight animation. Deltas are applied before
	// skinning/world transforms in the loop below.
	morph_result, morph_err := apply_morph_targets(state, primitive, morph_weights, vertex_count, positions, &attrs, scratch)
	if morph_err != .None {
		return morph_err
	}

	warn_unusable_weights(state, node_index, morph_result.count)
	prim_morph_count := morph_result.count
	prim_morph_start := morph_result.start
	prim_morphed := morph_result.morphed
	bind_pos_src := morph_result.bind_pos
	bind_norm_src := morph_result.bind_norm
	bind_tan_src := morph_result.bind_tan
	bind_uv_src := morph_result.bind_uv
	bind_uv1_src := morph_result.bind_uv1
	bind_color_src := morph_result.bind_color
	normal_rows, determinant := normal_matrix(world)
	// An animation may grow a node from zero scale, hiding it until then.
	moves := node_index >= 0 && node_index < len(state.node_moves) && state.node_moves[node_index]
	if skin_mats == nil && determinant == 0 && !moves {
		return asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"node %d: world transform has determinant %v (a scale of 0), allowed only if an animation moves the node",
			node_index,
			determinant,
		)
	}

	base := len(state.mesh.positions)
	vert_ctx := Prim_Vertex_Ctx {
		state            = state,
		vertex_count     = vertex_count,
		world            = world,
		positions        = positions,
		normals          = attrs.normals,
		tangents         = attrs.tangents,
		uvs              = attrs.uvs,
		uv1s             = attrs.uv1s,
		colors           = attrs.colors,
		color_components = attrs.color_components,
		authored         = attrs.authored,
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
		logs.debug(.Gltf, "in the vertices of a primitive with skin %d", skin_index)
		return vert_err
	}

	topology: mesh.Topology = .Triangles
	switch prim_mode {
	case .Points:
		topology = .Points
	case .Lines, .Line_Loop, .Line_Strip:
		topology = .Lines
	case .Triangles, .Triangle_Strip, .Triangle_Fan:
	}
	// Lines and points without normals are drawn unlit and keep the default.
	if .Normal not_in attrs.authored && topology == .Triangles {
		logs.debug(
			.Gltf,
			"node %d: primitive has no normals, computing them from its triangles",
			node_index,
		)
		append(&state.needs_normals, [2]int{base, base + vertex_count})
	}
	if .Tangent not_in attrs.authored {
		logs.debug(
			.Gltf,
			"node %d: primitive has no tangents, so the tangents of the whole file are computed",
			node_index,
		)
		state.any_tangent_missing = true
	}

	index_start, emit_err := emit_primitive_indices(
		state,
		doc,
		primitive,
		prim_mode,
		vertex_count,
		base,
		scratch,
	)
	if emit_err != .None {
		return emit_err
	}

	mirrored := skin_mats == nil && determinant < 0 && topology == .Triangles
	if mirrored {
		turn_round(state.mesh.indices[index_start:])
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
			topology = topology,
			material_index = material_index,
			skin_index = skin_index,
			skinned = skin_mats != nil,
			node_scale = 1 if skin_mats != nil else math.pow(abs(determinant), 1.0 / 3),
			authored = attrs.authored,
			node_index = node_index,
			mirrored = mirrored,
			morph_count = prim_morph_count,
			morph_start = prim_morph_start,
			morph_weights = morph_weights,
			morphed = prim_morphed,
			variant_materials = variant_materials,
		},
	)
	logs.trace(
		.Gltf,
		"node %d: primitive mode %d, %d vertices, %d indices, material %d, skin %d, %d morph targets",
		node_index,
		int(prim_mode),
		vertex_count,
		len(state.mesh.indices) - index_start,
		material_index,
		skin_index,
		prim_morph_count,
	)
	return .None
}
