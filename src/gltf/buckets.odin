package gltf

import "base:runtime"
import "core:encoding/json"
import "core:time"
import "src:asset"
import "src:logs"
import materials "src:material"
import meshes "src:mesh"
import "src:vmath"

// What the records of one submesh share besides their variant materials.
@(private)
Bucket_Key :: struct {
	material: int,
	topology: meshes.Topology,
	// Lines or points without normals.
	unlit:    bool,
	// Of the nodes that place it, where a material measures a volume in mesh
	// units; 0 where none does.
	scale:    f32,
}

// Records grouped into submeshes: entry i of `subs`, `keys` and `variant_sigs`
// describes the same one.
@(private)
Bucket_Result :: struct {
	subs:          [dynamic]Submesh,
	keys:          [dynamic]Bucket_Key,
	variant_sigs:  [dynamic][]int,
	rig_taken:     []bool, // rigs some submesh part owns
	variant_count: int,
}

@(private = "file")
new_bucket :: proc(
	key: Bucket_Key,
	variant_count: int,
	allocator: runtime.Allocator,
) -> (
	sub: Submesh,
) {
	new_mesh := &sub.mesh
	new_mesh.topology = key.topology
	new_mesh.positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	new_mesh.normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	new_mesh.uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	new_mesh.uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	new_mesh.tangents = make([dynamic]vmath.Vec4, 0, 64, allocator)
	new_mesh.colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	new_mesh.indices = make([dynamic]u32, 0, 64, allocator)
	sub.bind_uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	sub.bind_uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	sub.bind_colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	sub.morph_uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	sub.morph_uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	sub.morph_colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	sub.parts = make([dynamic]Anim_Part, allocator)
	sub.bind_positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	sub.bind_normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	sub.bind_tangents = make([dynamic]vmath.Vec4, 0, 64, allocator)
	sub.bind_joints = make([dynamic]u32, 0, 64, allocator)
	sub.bind_weights = make([dynamic]f32, 0, 64, allocator)
	sub.morph_positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	sub.morph_normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	sub.morph_tangents = make([dynamic]vmath.Vec3, 0, 64, allocator)
	if variant_count > 0 {
		sub.variant_materials = make([dynamic]materials.Loaded, variant_count, allocator)
		sub.variant_present = make([]bool, variant_count, allocator)
	}
	return sub
}

// Appends the vertices, animation part, morph deltas and indices of one record.
@(private = "file")
append_record :: proc(
	state: ^Build_State,
	sub: ^Submesh,
	record: Prim_Record,
	rig_taken: []bool,
	has_tangents: bool,
	allocator: runtime.Allocator,
) {
	mesh := &sub.mesh
	new_base := len(mesh.positions)
	append(
		&mesh.positions,
		..state.mesh.positions[record.vert_start:record.vert_start + record.vert_count],
	)
	append(
		&mesh.normals,
		..state.mesh.normals[record.vert_start:record.vert_start + record.vert_count],
	)
	append(&mesh.uvs, ..state.mesh.uvs[record.vert_start:record.vert_start + record.vert_count])
	append(&mesh.uv1s, ..state.mesh.uv1s[record.vert_start:record.vert_start + record.vert_count])
	if has_tangents {
		append(
			&mesh.tangents,
			..state.mesh.tangents[record.vert_start:record.vert_start + record.vert_count],
		)
	}

	append(
		&mesh.colors,
		..state.mesh.colors[record.vert_start:record.vert_start + record.vert_count],
	)

	range_end := record.vert_start + record.vert_count
	append(&sub.bind_uvs, ..state.bind_uvs[record.vert_start:range_end])
	append(&sub.bind_uv1s, ..state.bind_uv1s[record.vert_start:range_end])
	append(&sub.bind_colors, ..state.bind_colors[record.vert_start:range_end])
	append(&sub.bind_positions, ..state.bind_positions[record.vert_start:range_end])
	append(&sub.bind_normals, ..state.bind_normals[record.vert_start:range_end])
	append(&sub.bind_tangents, ..state.bind_tangents[record.vert_start:range_end])
	append(&sub.bind_joints, ..state.bind_joints[record.vert_start * 4:range_end * 4])
	append(&sub.bind_weights, ..state.bind_weights[record.vert_start * 4:range_end * 4])
	rig_index := -1
	if record.skinned {
		if record.skin_index >= 0 && record.skin_index < len(state.rigs) {
			rig_index = record.skin_index
		}
	} else if state.node_rig >= 0 &&
	   (state.node_moves[record.node_index] ||
			   (record.morph_count > 0 && state.node_morphs[record.node_index])) {
		rig_index = state.node_rig
	}
	if rig_index >= 0 {
		part := Anim_Part {
			first_vertex         = new_base,
			vertex_count         = record.vert_count,
			first_index          = len(mesh.indices),
			index_count          = record.index_count,
			rig                  = state.rigs[rig_index],
			rig_owned            = !rig_taken[rig_index],
			node                 = -1 if record.skinned else record.node_index,
			mirrored             = record.mirrored,
			normals_valid        = record.has_normals,
			tangents_valid       = record.has_tangents,
			morph_node           = record.node_index,
			morph_start          = len(sub.morph_positions),
			morph_count          = record.morph_count,
			morph_normals_valid  = record.morph_normals_complete,
			morph_tangents_valid = record.morph_tangents_complete,
			morph_uvs_valid      = record.morph_uvs_complete,
			morph_uv1s_valid     = record.morph_uv1s_complete,
			morph_colors_valid   = record.morph_colors_complete,
		}
		if record.morph_count > 0 {
			part.morph_weights_static = make([]f32, len(record.morph_weights), allocator)
			copy(part.morph_weights_static, record.morph_weights)
		}

		rig_taken[rig_index] = true
		append(&sub.parts, part)
	}
	if record.morph_count > 0 {
		morph_end := record.morph_start + record.morph_count * record.vert_count
		append(&sub.morph_positions, ..state.morph_pos_deltas[record.morph_start:morph_end])
		append(&sub.morph_normals, ..state.morph_norm_deltas[record.morph_start:morph_end])
		append(&sub.morph_tangents, ..state.morph_tan_deltas[record.morph_start:morph_end])
		append(&sub.morph_uvs, ..state.morph_uv_deltas[record.morph_start:morph_end])
		append(&sub.morph_uv1s, ..state.morph_uv1_deltas[record.morph_start:morph_end])
		append(&sub.morph_colors, ..state.morph_color_deltas[record.morph_start:morph_end])
	}
	for index in state.mesh.indices[record.index_start:record.index_start + record.index_count] {
		append(&mesh.indices, u32(new_base) + (index - u32(record.vert_start)))
	}
}

// Whether any of the materials a primitive can be drawn with is a volume.
@(private = "file")
has_volume :: proc(doc: ^Doc, material: int, variants: []int) -> bool {
	volume :: proc(materials: json.Array, index: int) -> bool {
		// None is a normal answer.
		if index < 0 || index >= len(materials) {
			return false
		}
		entry, entry_err := object_at(materials, index)
		if entry_err != .None {
			return false
		}

		value := field(entry, "extensions") or_return
		extensions := as_object(value) or_return
		_, found := field(extensions, "KHR_materials_volume")
		return found
	}

	materials, err := array_field(doc.root, "materials")
	if err != .None {
		return false
	}
	if volume(materials, material) {
		return true
	}
	for index in variants {
		if volume(materials, index) {
			return true
		}
	}
	return false
}

@(private)
bucket_records :: proc(
	state: ^Build_State,
	doc: ^Doc,
	allocator := context.allocator,
) -> (
	result: Bucket_Result,
) {
	result.subs = make([dynamic]Submesh, 0, 4, allocator)
	result.keys = make([dynamic]Bucket_Key, 0, 4, allocator)
	result.variant_count = 0
	if root_ext_value, has_root_ext := field(doc.root, "extensions"); has_root_ext {
		if root_ext_obj, root_ext_ok := as_object(root_ext_value); root_ext_ok {
			if root_pl_value, has_root_pl := field(root_ext_obj, "KHR_materials_variants");
			   has_root_pl {
				if root_pl_obj, root_pl_ok := as_object(root_pl_value); root_pl_ok {
					if variants_value, has_variants := field(root_pl_obj, "variants");
					   has_variants {
						if variants_arr, variants_ok := as_array(variants_value); variants_ok {
							result.variant_count = len(variants_arr)
						} else {
							logs.warn(
								.Gltf,
								"KHR_materials_variants: \"variants\" is not an array, loading without material variants",
							)
						}
					}
				}
			}
		}
	}

	has_tangents := len(state.mesh.tangents) == len(state.mesh.positions)
	result.rig_taken = make([]bool, len(state.rigs), context.temp_allocator)
	for record in state.records {
		key := Bucket_Key {
			material = record.material_index,
			topology = record.topology,
			unlit    = record.topology != .Triangles && !record.has_normals,
		}
		if has_volume(doc, record.material_index, record.variant_materials) {
			// Rotations leave rounding noise in the scale, which must not keep
			// instances of one size apart.
			key.scale = transmute(f32)(transmute(u32)record.node_scale & 0xFFFF_F000)
		}

		bucket := -1
		for bi in 0 ..< len(result.keys) {
			if result.keys[bi] == key {
				sig_match := true
				if result.variant_count > 0 {
					for vi in 0 ..< result.variant_count {
						if result.variant_sigs[bi][vi] != record.variant_materials[vi] {
							sig_match = false
							break
						}
					}
				}
				if sig_match {
					bucket = bi
					break
				}
			}
		}
		if bucket < 0 {
			bucket = len(result.keys)
			append(&result.keys, key)
			append(&result.variant_sigs, record.variant_materials)
			append(&result.subs, new_bucket(key, result.variant_count, allocator))
		}
		append_record(
			state,
			&result.subs[bucket],
			record,
			result.rig_taken,
			has_tangents,
			allocator,
		)
	}
	return result
}

// Frees the build state once its records live in submeshes. Rigs no submesh
// took are destroyed.
@(private = "file")
release_build_state :: proc(state: ^Build_State, rig_taken: []bool) {
	for ri in 0 ..< len(state.rigs) {
		if !rig_taken[ri] {
			skin_rig_destroy(state.rigs[ri])
		}
	}

	delete(state.rigs)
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
	delete(state.records)
	meshes.destroy(&state.mesh)
}

// Gives back what growing the arrays left over, and the rest pose of a submesh in
// which nothing moves.
@(private = "file")
trim_submesh :: proc(sub: ^Submesh) {
	drop :: proc(array: ^[dynamic]$T) {
		delete(array^)
		array^ = {}
	}

	mesh := &sub.mesh
	shrink(&mesh.positions)
	shrink(&mesh.normals)
	shrink(&mesh.uvs)
	shrink(&mesh.uv1s)
	shrink(&mesh.tangents)
	shrink(&mesh.colors)
	shrink(&mesh.indices)
	if len(sub.parts) > 0 {
		shrink(&sub.bind_positions)
		shrink(&sub.bind_normals)
		shrink(&sub.bind_tangents)
		shrink(&sub.bind_joints)
		shrink(&sub.bind_weights)
		shrink(&sub.bind_uvs)
		shrink(&sub.bind_uv1s)
		shrink(&sub.bind_colors)
		return
	}

	drop(&sub.bind_positions)
	drop(&sub.bind_normals)
	drop(&sub.bind_tangents)
	drop(&sub.bind_joints)
	drop(&sub.bind_weights)
	drop(&sub.bind_uvs)
	drop(&sub.bind_uv1s)
	drop(&sub.bind_colors)
}

// Decodes the materials of one submesh, so that destroying it frees whatever
// an error leaves behind.
@(private = "file")
decode_submesh_materials :: proc(
	doc: ^Doc,
	sub: ^Submesh,
	key: Bucket_Key,
	variant_sig: []int,
) -> asset.Error {
	sub.material = decode_material(doc, key.material) or_return
	sub.material.factors.unlit ||= key.unlit
	sub.material.factors.thickness *= key.scale
	for v in 0 ..< len(sub.variant_present) {
		if variant_sig[v] < 0 {
			continue
		}

		loaded, variant_err := decode_material(doc, variant_sig[v])
		if variant_err != .None {
			logs.debug(.Gltf, "in material %d of material variant %d", variant_sig[v], v)
			return variant_err
		}

		sub.variant_materials[v] = loaded
		sub.variant_materials[v].factors.unlit ||= key.unlit
		sub.variant_materials[v].factors.thickness *= key.scale
		sub.variant_present[v] = true
	}
	return .None
}

@(private)
build_submeshes :: proc(
	state: ^Build_State,
	doc: ^Doc,
	allocator := context.allocator,
) -> (
	[dynamic]Submesh,
	asset.Error,
) {
	start := time.tick_now()
	primitive_count := len(state.records)
	result := bucket_records(state, doc, allocator)
	defer delete(result.variant_sigs)
	defer delete(result.keys)
	// Before the textures, which need the room.
	release_build_state(state, result.rig_taken)
	for &sub in result.subs {
		trim_submesh(&sub)
	}

	// In the order the loop below decodes them.
	decoded_materials := make([dynamic]int, context.temp_allocator)
	for key, bi in result.keys {
		append(&decoded_materials, key.material)
		for v in 0 ..< result.variant_count {
			if result.variant_sigs[bi][v] >= 0 {
				append(&decoded_materials, result.variant_sigs[bi][v])
			}
		}
	}

	prebuild_textures(doc, decoded_materials[:])
	defer destroy_prebuilt(doc)

	err: asset.Error
	for bi in 0 ..< len(result.subs) {
		sub, key := &result.subs[bi], result.keys[bi]
		err = decode_submesh_materials(doc, sub, key, result.variant_sigs[bi])
		if err != .None {
			logs.debug(.Gltf, "in submesh %d, base material %d", bi, key.material)
			destroy(&result.subs)
			break
		}
	}

	if err != .None {
		return nil, err
	}
	vertex_total, index_total := 0, 0
	for &sub in result.subs {
		vertex_total += len(sub.mesh.positions)
		index_total += len(sub.mesh.indices)
	}
	logs.debug(
		.Gltf,
		"built %d submeshes from %d primitives: %d vertices, %d triangles, with materials in %.1f ms",
		len(result.subs),
		primitive_count,
		vertex_total,
		index_total / 3,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return result.subs, .None
}
