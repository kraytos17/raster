package gltf

import "base:runtime"
import json "core:encoding/json"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "src:assets"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is
// a typed assets.Asset_Error, never a partial mesh.

@(private)
Buffer_Data :: struct {
	data:  []byte,
	owned: bool,
}

@(private)
Doc :: struct {
	arena:          vmem.Arena,
	root:           json.Object,
	buffers:        [dynamic]Buffer_Data,
	base_directory: string,
	allocator:      runtime.Allocator,
	is_glb:         bool,
}

// Scratch allocator for doc-internal parse allocations (buffers, sparse
// temp indices/values, image decode storage). Freed wholesale by
// doc_destroy; escaping allocations keep using doc.allocator.
@(private)
doc_scratch_allocator :: proc(doc: ^Doc) -> mem.Allocator {
	return vmem.arena_allocator(&doc.arena)
}

doc_destroy :: proc(doc: ^Doc) {
	vmem.arena_destroy(&doc.arena)
	free(doc, doc.allocator)
}

@(private)
resolve_buffers :: proc(doc: ^Doc, bin_data: []byte) -> assets.Asset_Error {
	arr, arr_err := array_field(doc.root, "buffers")
	if arr_err != .None {
		return arr_err
	}

	doc.buffers = make([dynamic]Buffer_Data, 0, len(arr), doc_scratch_allocator(doc))
	for index in 0 ..< len(arr) {
		entry, obj_err := object_at(arr, index)
		if obj_err != .None {
			return obj_err
		}

		buffer_data: Buffer_Data
		uri_value, has_uri := field(entry, "uri")
		if !has_uri {
			if !doc.is_glb || index != 0 {
				return .MalformedGltf
			}
			buffer_data = {
				data  = bin_data,
				owned = false,
			}
		} else {
			uri, is_string := uri_value.(json.String)
			if !is_string {
				return .MalformedGltf
			}
			if strings.has_prefix(string(uri), "data:") {
				decoded, dec_err := decode_data_uri(string(uri), doc_scratch_allocator(doc))
				if dec_err != .None {
					return dec_err
				}
				buffer_data = {
					data  = decoded,
					owned = true,
				}
			} else {
				path, path_err := join_relative(doc, string(uri))
				if path_err != .None {
					return path_err
				}

				defer delete(path, doc.allocator)
				contents, read_err := os.read_entire_file(path, doc_scratch_allocator(doc))
				if read_err != nil {
					return .FileNotFound
				}
				buffer_data = {
					data  = contents,
					owned = true,
				}
			}
		}

		byte_length, length_err := int_field(entry, "byteLength", -1)
		if length_err != .None {
			return length_err
		}
		if byte_length > len(buffer_data.data) {
			return .MalformedGltf
		}
		append(&doc.buffers, buffer_data)
	}
	return .None
}

@(private)
Accessor_Info :: struct {
	buffer_index:   int,
	offset:         int,
	stride:         int,
	component_type: int,
	component_size: int,
	components:     int,
	count:          int,
	normalized:     bool,
}

@(private)
parse_container :: proc(
	data: []byte,
	base_directory: string,
	allocator := context.allocator,
) -> (
	^Doc,
	json.Value,
	[]byte,
	assets.Asset_Error,
) {
	json_data := data
	bin_data: []byte
	is_glb := false
	if len(data) >= 4 && data[0] == 'g' && data[1] == 'l' && data[2] == 'T' && data[3] == 'F' {
		is_glb = true
		if len(data) < 12 {
			return nil, {}, nil, .MalformedGltf
		}

		version := read_u32(data, 4)
		length := read_u32(data, 8)
		if version != 2 || length < 12 || int(length) > len(data) {
			return nil, {}, nil, .MalformedGltf
		}

		end := int(length)
		offset := 12
		seen_json := false
		for offset < end {
			if offset + 8 > end {
				return nil, {}, nil, .MalformedGltf
			}

			chunk_length := int(read_u32(data, offset))
			chunk_type := read_u32(data, offset + 4)
			if chunk_length < 0 || offset + 8 + chunk_length > end {
				return nil, {}, nil, .MalformedGltf
			}

			chunk := data[offset + 8:offset + 8 + chunk_length]
			if !seen_json {
				if chunk_type != 0x4E4F534A {
					return nil, {}, nil, .MalformedGltf
				}

				json_data = chunk
				seen_json = true
			} else if chunk_type == 0x004E4942 && bin_data == nil {
				bin_data = chunk
			}
			offset += 8 + chunk_length
		}
		if !seen_json {
			return nil, {}, nil, .MalformedGltf
		}
	}

	root_value, parse_err := json.parse_bytes(json_data, .JSON, false, allocator)
	if parse_err != nil {
		return nil, {}, nil, .MalformedGltf
	}

	root, root_ok := as_object(root_value)
	if !root_ok {
		json.destroy_value(root_value, allocator)
		return nil, {}, nil, .MalformedGltf
	}

	doc := new(Doc, allocator)
	doc.root = root
	doc.base_directory = base_directory
	doc.allocator = allocator
	doc.is_glb = is_glb
	if arena_err := vmem.arena_init_growing(&doc.arena); arena_err != nil {
		free(doc, allocator)
		json.destroy_value(root_value, allocator)
		return nil, {}, nil, .AllocationFailed
	}
	return doc, root_value, bin_data, .None
}

@(private)
build_submeshes :: proc(
	state: ^Build_State,
	doc: ^Doc,
	allocator := context.allocator,
) -> (
	[dynamic]Submesh,
	assets.Asset_Error,
) {
	sub_list := make([dynamic]Submesh, 0, 4, allocator)
	bucket_materials := make([dynamic]int, 0, 4, allocator)
	bucket_variant_sigs: [dynamic][]int
	defer delete(bucket_variant_sigs)

	variant_count := 0
	if root_ext_value, has_root_ext := field(doc.root, "extensions"); has_root_ext {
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

	has_tangents := len(state.mesh.tangents) == len(state.mesh.positions)
	rig_taken := make([]bool, len(state.rigs), context.temp_allocator)
	for record in state.records {
		bucket := -1
		for bi in 0 ..< len(bucket_materials) {
			if bucket_materials[bi] == record.material_index {
				sig_match := true
				if variant_count > 0 {
					for vi in 0 ..< variant_count {
						if bucket_variant_sigs[bi][vi] != record.variant_materials[vi] {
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
			bucket = len(bucket_materials)
			append(&bucket_materials, record.material_index)
			append(&bucket_variant_sigs, record.variant_materials)
			append(&sub_list, Submesh{})

			new_mesh := &sub_list[bucket].mesh
			new_mesh.positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
			new_mesh.normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
			new_mesh.uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
			new_mesh.uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
			new_mesh.tangents = make([dynamic]vmath.Vec4, 0, 64, allocator)
			new_mesh.colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
			new_mesh.indices = make([dynamic]u32, 0, 64, allocator)
			sub_list[bucket].bind_uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
			sub_list[bucket].bind_uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
			sub_list[bucket].bind_colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
			sub_list[bucket].morph_uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
			sub_list[bucket].morph_uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
			sub_list[bucket].morph_colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
			sub_list[bucket].bind_positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
			sub_list[bucket].bind_normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
			sub_list[bucket].bind_tangents = make([dynamic]vmath.Vec4, 0, 64, allocator)
			sub_list[bucket].bind_joints = make([dynamic]u32, 0, 64, allocator)
			sub_list[bucket].bind_weights = make([dynamic]f32, 0, 64, allocator)
			sub_list[bucket].morph_positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
			sub_list[bucket].morph_normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
			sub_list[bucket].morph_tangents = make([dynamic]vmath.Vec3, 0, 64, allocator)
			sub_list[bucket].morph_node = -1
			if variant_count > 0 {
				sub_list[bucket].variant_materials = make(
					[dynamic]assets.Loaded_Pbr_Material,
					variant_count,
					allocator,
				)
				sub_list[bucket].variant_present = make([]bool, variant_count, allocator)
			}
		}

		bucket_mesh := &sub_list[bucket].mesh
		new_base := len(bucket_mesh.positions)
		append(
			&bucket_mesh.positions,
			..state.mesh.positions[record.vert_start:record.vert_start + record.vert_count],
		)
		append(
			&bucket_mesh.normals,
			..state.mesh.normals[record.vert_start:record.vert_start + record.vert_count],
		)
		append(
			&bucket_mesh.uvs,
			..state.mesh.uvs[record.vert_start:record.vert_start + record.vert_count],
		)
		append(
			&bucket_mesh.uv1s,
			..state.mesh.uv1s[record.vert_start:record.vert_start + record.vert_count],
		)
		if has_tangents {
			append(
				&bucket_mesh.tangents,
				..state.mesh.tangents[record.vert_start:record.vert_start + record.vert_count],
			)
		}

		append(
			&bucket_mesh.colors,
			..state.mesh.colors[record.vert_start:record.vert_start + record.vert_count],
		)

		bsub := &sub_list[bucket]
		range_end := record.vert_start + record.vert_count
		append(&bsub.bind_uvs, ..state.bind_uvs[record.vert_start:range_end])
		append(&bsub.bind_uv1s, ..state.bind_uv1s[record.vert_start:range_end])
		append(&bsub.bind_colors, ..state.bind_colors[record.vert_start:range_end])
		append(&bsub.bind_positions, ..state.bind_positions[record.vert_start:range_end])
		append(&bsub.bind_normals, ..state.bind_normals[record.vert_start:range_end])
		append(&bsub.bind_tangents, ..state.bind_tangents[record.vert_start:range_end])
		if record.skinned {
			append(&bsub.bind_joints, ..state.bind_joints[record.vert_start * 4:range_end * 4])
			append(&bsub.bind_weights, ..state.bind_weights[record.vert_start * 4:range_end * 4])
			first_claim := bsub.skin_rig == nil
			if record.skin_index >= 0 && record.skin_index < len(state.rigs) {
				bsub.skin_rig = state.rigs[record.skin_index]
				if first_claim && !rig_taken[record.skin_index] {
					rig_taken[record.skin_index] = true
					bsub.rig_owned = true
				}
			}
			if first_claim {
				bsub.bind_normals_valid = record.has_normals
				bsub.bind_tangents_valid = record.has_tangents
			} else {
				bsub.bind_normals_valid &&= record.has_normals
				bsub.bind_tangents_valid &&= record.has_tangents
			}
		}
		if record.morph_count > 0 {
			morph_end := record.morph_start + record.morph_count * record.vert_count
			append(&bsub.morph_positions, ..state.morph_pos_deltas[record.morph_start:morph_end])
			append(&bsub.morph_normals, ..state.morph_norm_deltas[record.morph_start:morph_end])
			append(&bsub.morph_tangents, ..state.morph_tan_deltas[record.morph_start:morph_end])
			append(&bsub.morph_uvs, ..state.morph_uv_deltas[record.morph_start:morph_end])
			append(&bsub.morph_uv1s, ..state.morph_uv1_deltas[record.morph_start:morph_end])
			append(&bsub.morph_colors, ..state.morph_color_deltas[record.morph_start:morph_end])
			if bsub.morph_count == 0 {
				bsub.morph_count = record.morph_count
				bsub.morph_node = record.node_index
				bsub.morph_weights_static = make([]f32, len(record.morph_weights), allocator)
				copy(bsub.morph_weights_static, record.morph_weights)
				bsub.morph_normals_valid = record.morph_normals_complete
				bsub.morph_tangents_valid = record.morph_tangents_complete
				bsub.morph_uvs_valid = record.morph_uvs_complete
				bsub.morph_uv1s_valid = record.morph_uv1s_complete
				bsub.morph_colors_valid = record.morph_colors_complete
			} else {
				bsub.morph_normals_valid &&= record.morph_normals_complete
				bsub.morph_tangents_valid &&= record.morph_tangents_complete
				bsub.morph_uvs_valid &&= record.morph_uvs_complete
				bsub.morph_uv1s_valid &&= record.morph_uv1s_complete
				bsub.morph_colors_valid &&= record.morph_colors_complete
			}
			if !record.skinned && bsub.skin_rig == nil && len(state.rigs) > 0 {
				bsub.skin_rig = state.rigs[0]
				if !rig_taken[0] {
					rig_taken[0] = true
					bsub.rig_owned = true
				}
			}
		}
		for index in state.mesh.indices[record.index_start:record.index_start + record.index_count] {
			append(&bucket_mesh.indices, u32(new_base) + (index - u32(record.vert_start)))
		}
	}
	for bi in 0 ..< len(sub_list) {
		decoded, material_err := decode_material(doc, bucket_materials[bi])
		if material_err != .None {
			destroy_submeshes(&sub_list)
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
			delete(bucket_materials)
			assets.mesh_destroy(&state.mesh)
			return nil, material_err
		}

		sub_list[bi].material = decoded
		{
			variant_err: assets.Asset_Error = .None
			for v in 0 ..< variant_count {
				sig := bucket_variant_sigs[bi]
				if sig[v] < 0 {
					continue
				}

				decoded_v, v_err := decode_material(doc, sig[v])
				if v_err != .None {
					variant_err = v_err
					break
				}

				sub_list[bi].variant_materials[v] = decoded_v
				sub_list[bi].variant_present[v] = true
			}
			if variant_err != .None {
				destroy_submeshes(&sub_list)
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
				delete(bucket_materials)
				assets.mesh_destroy(&state.mesh)
				return nil, variant_err
			}
		}
	}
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
	delete(bucket_materials)
	assets.mesh_destroy(&state.mesh)
	return sub_list, .None
}

parse_bytes :: proc(
	data: []byte,
	base_directory: string,
	allocator := context.allocator,
	authored_camera: ^Authored_Camera = nil,
	lights: ^[dynamic]Light = nil,
	variant_names: ^[dynamic]string = nil,
) -> (
	submeshes: [dynamic]Submesh,
	err: assets.Asset_Error,
) {
	doc, root_value, bin_data, container_err := parse_container(data, base_directory, allocator)
	if container_err != .None {
		return {}, container_err
	}

	defer json.destroy_value(root_value, allocator)
	defer doc_destroy(doc)
	root := doc.root
	if required_value, present := field(root, "extensionsRequired"); present {
		required, required_ok := as_array(required_value)
		if !required_ok {
			return {}, .MalformedGltf
		}
		for entry in required {
			name, name_ok := entry.(json.String)
			if !name_ok {
				return {}, .MalformedGltf
			}
			if name != "KHR_materials_clearcoat" &&
			   name != "KHR_texture_transform" &&
			   name != "KHR_materials_specular" &&
			   name != "KHR_materials_unlit" &&
			   name != "KHR_materials_sheen" &&
			   name != "KHR_materials_anisotropy" &&
			   name != "KHR_materials_iridescence" &&
			   name != "KHR_materials_transmission" &&
			   name != "KHR_materials_volume" &&
			   name != "KHR_lights_punctual" &&
			   name != "KHR_materials_variants" &&
			   name != "KHR_materials_ior" &&
			   name != "KHR_materials_emissive_strength" &&
			   name != "KHR_mesh_quantization" {
				return {}, .UnsupportedGltf
			}
		}
	}

	buffers_err := resolve_buffers(doc, bin_data)
	if buffers_err != .None {
		return {}, buffers_err
	}

	state := Build_State {
		doc = doc,
	}

	nodes_array, nodes_err := array_field(doc.root, "nodes")
	if nodes_err != .None {
		return {}, nodes_err
	}

	state.node_worlds = make([dynamic]vmath.Mat4, len(nodes_array), allocator)
	for &node_world in state.node_worlds {
		node_world = vmath.identity()
	}

	skins_array, skins_err := array_field(doc.root, "skins")
	has_anims_field := false
	if anims_value, has_anims := field(doc.root, "animations"); has_anims {
		_, anims_is_array := as_array(anims_value)
		has_anims_field = anims_is_array
	}
	if skins_err == .None && (len(skins_array) > 0 || has_anims_field) {
		if rig_err := build_rigs(&state, nodes_array, skins_array, allocator); rig_err != .None {
			build_destroy(&state)
			return {}, rig_err
		}
	}

	state.bind_positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.bind_normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.bind_tangents = make([dynamic]vmath.Vec4, 0, 64, allocator)
	state.bind_joints = make([dynamic]u32, 0, 64, allocator)
	state.bind_weights = make([dynamic]f32, 0, 64, allocator)
	state.morph_pos_deltas = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.morph_norm_deltas = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.morph_tan_deltas = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.bind_uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.bind_uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.bind_colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	state.morph_uv_deltas = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.morph_uv1_deltas = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.morph_color_deltas = make([dynamic]vmath.Vec4, 0, 64, allocator)

	state.mesh.positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.mesh.colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	state.mesh.normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.mesh.uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.mesh.uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.mesh.indices = make([dynamic]u32, 0, 64, allocator)
	state.path = make([dynamic]int, 0, 16, allocator)
	state.records = make([dynamic]Prim_Record, 0, 16, allocator)
	scene_index, scene_err := int_field(root, "scene", 0)
	if scene_err != .None {
		build_destroy(&state)
		return {}, scene_err
	}

	scenes, scenes_err := array_field(root, "scenes")
	if scenes_err != .None {
		build_destroy(&state)
		return {}, scenes_err
	}
	if len(scenes) == 0 {
		build_destroy(&state)
		return {}, .MalformedGltf
	}

	scene_obj, scene_obj_err := object_at(scenes, scene_index)
	if scene_obj_err != .None {
		build_destroy(&state)
		return {}, scene_obj_err
	}

	roots, roots_err := array_field(scene_obj, "nodes")
	if roots_err != .None {
		build_destroy(&state)
		return {}, roots_err
	}
	// Pass 0 records joint world matrices everywhere in the graph; pass 1
	// appends geometry. A mesh node may be visited before its joint
	// children, so skinning cannot rely on single-pass ordering.
	for pass in 0 ..< 2 {
		state.skip_meshes = pass == 0
		for rv in roots {
			root_index, rok := gltf_int(rv)
			if !rok {
				build_destroy(&state)
				return {}, .MalformedGltf
			}

			visit_err := visit_node(&state, root_index, vmath.identity(), 0)
			if visit_err != .None {
				build_destroy(&state)
				return {}, visit_err
			}
		}
	}

	state.skip_meshes = false
	if authored_camera != nil {
		cam_err := extract_authored_camera(&state, roots, authored_camera)
		if cam_err != .None {
			build_destroy(&state)
			return {}, cam_err
		}
	}
	if lights != nil {
		lights_err := collect_lights(&state, roots, lights)
		if lights_err != .None {
			build_destroy(&state)
			return {}, lights_err
		}
	}
	if variant_names != nil {
		names_err := extract_variant_names(&state, variant_names)
		if names_err != .None {
			build_destroy(&state)
			return {}, names_err
		}
	}
	if len(state.mesh.indices) == 0 {
		build_destroy(&state)
		return {}, .EmptyMesh
	}
	if len(state.needs_normals) > 0 {
		fill_missing_normals(&state)
	}
	if state.any_tangent_missing {
		if len(state.mesh.tangents) > 0 {
			clear(&state.mesh.tangents)
		}

		state.any_tangent_missing = false
		assets.compute_tangent_frames(&state.mesh)
	}

	delete(state.needs_normals)
	delete(state.path)
	delete(state.node_worlds)
	sub_list, bucket_err := build_submeshes(&state, doc, allocator)
	if bucket_err != .None {
		return {}, bucket_err
	}
	return sub_list, .None
}

load :: proc(
	path: string,
	allocator := context.allocator,
	authored_camera: ^Authored_Camera = nil,
	lights: ^[dynamic]Light = nil,
	variant_names: ^[dynamic]string = nil,
) -> (
	submeshes: [dynamic]Submesh,
	err: assets.Asset_Error,
) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(data, allocator)
	directory := filepath.dir(path)
	if len(directory) == 0 {
		directory = "."
	}
	return parse_bytes(data, directory, allocator, authored_camera, lights, variant_names)
}

@(private)
extract_variant_names :: proc(state: ^Build_State, out: ^[dynamic]string) -> assets.Asset_Error {
	if ext_value, has_ext := field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return .MalformedGltf
		}
		if pl_value, has_pl := field(ext_obj, "KHR_materials_variants"); has_pl {
			pl_obj, pl_ok := as_object(pl_value)
			if !pl_ok {
				return .MalformedGltf
			}
			if variants_value, has_variants := field(pl_obj, "variants"); has_variants {
				variants_arr, variants_ok := as_array(variants_value)
				if !variants_ok {
					return .MalformedGltf
				}
				for entry_value in variants_arr {
					entry, entry_ok := as_object(entry_value)
					if !entry_ok {
						return .MalformedGltf
					}

					name_value, has_name := field(entry, "name")
					name_str, name_ok := name_value.(json.String)
					if !has_name || !name_ok {
						return .MalformedGltf
					}
					append(out, strings.clone(string(name_str), state.doc.allocator))
				}
			}
		}
	}
	return .None
}

submesh_variant_material :: proc(
	sub: ^Submesh,
	variant_index: int,
) -> (
	material: ^assets.Loaded_Pbr_Material,
	ok: bool,
) {
	if variant_index < 0 {
		return &sub.material, true
	}
	if variant_index >= len(sub.variant_present) || !sub.variant_present[variant_index] {
		return nil, false
	}
	return &sub.variant_materials[variant_index], true
}

destroy_submeshes :: proc(submeshes: ^[dynamic]Submesh) {
	for i in 0 ..< len(submeshes^) {
		assets.mesh_destroy(&submeshes^[i].mesh)
		assets.loaded_pbr_material_destroy(&submeshes^[i].material)
		for &vm in submeshes^[i].variant_materials {
			assets.loaded_pbr_material_destroy(&vm)
		}

		delete(submeshes^[i].variant_materials)
		delete(submeshes^[i].variant_present)
		delete(submeshes^[i].bind_positions)
		delete(submeshes^[i].bind_normals)
		delete(submeshes^[i].bind_tangents)
		delete(submeshes^[i].bind_joints)
		delete(submeshes^[i].bind_weights)
		delete(submeshes^[i].morph_positions)
		delete(submeshes^[i].morph_normals)
		delete(submeshes^[i].morph_tangents)
		delete(submeshes^[i].bind_uvs)
		delete(submeshes^[i].bind_uv1s)
		delete(submeshes^[i].bind_colors)
		delete(submeshes^[i].morph_uvs)
		delete(submeshes^[i].morph_uv1s)
		delete(submeshes^[i].morph_colors)
		delete(submeshes^[i].morph_weights_static)
		if submeshes^[i].skin_rig != nil && submeshes^[i].rig_owned {
			skin_rig_destroy(submeshes^[i].skin_rig)
		}
	}
	delete(submeshes^)
}
