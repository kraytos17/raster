package gltf

import "base:runtime"
import json "core:encoding/json"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "src:assets"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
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

// What the records of one submesh share besides their variant materials.
@(private)
Bucket_Key :: struct {
	material: int,
	topology: assets.Mesh_Topology,
	// Lines or points without normals.
	unlit:    bool,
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
		sub.variant_materials = make([dynamic]assets.Loaded_Pbr_Material, variant_count, allocator)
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
release_build_state :: proc(state: ^Build_State, rig_taken: []bool, keys: [dynamic]Bucket_Key) {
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
	delete(keys)
	assets.mesh_destroy(&state.mesh)
}

// Decodes the materials of one submesh, so that destroying it frees whatever
// an error leaves behind.
@(private = "file")
decode_submesh_materials :: proc(
	doc: ^Doc,
	sub: ^Submesh,
	key: Bucket_Key,
	variant_sig: []int,
) -> assets.Asset_Error {
	sub.material = decode_material(doc, key.material) or_return
	sub.material.factors.unlit ||= key.unlit
	for v in 0 ..< len(sub.variant_present) {
		if variant_sig[v] < 0 {
			continue
		}

		sub.variant_materials[v] = decode_material(doc, variant_sig[v]) or_return
		sub.variant_materials[v].factors.unlit ||= key.unlit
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
	assets.Asset_Error,
) {
	result := bucket_records(state, doc, allocator)
	defer delete(result.variant_sigs)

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

	err: assets.Asset_Error
	for bi in 0 ..< len(result.subs) {
		sub, key := &result.subs[bi], result.keys[bi]
		err = decode_submesh_materials(doc, sub, key, result.variant_sigs[bi])
		if err != .None {
			destroy_submeshes(&result.subs)
			break
		}
	}
	release_build_state(state, result.rig_taken, result.keys)
	if err != .None {
		return nil, err
	}
	return result.subs, .None
}

// Extensions a document may require and still load.
@(private = "file", rodata)
SUPPORTED_EXTENSIONS := [?]string {
	"KHR_materials_clearcoat",
	"KHR_texture_transform",
	"KHR_materials_specular",
	"KHR_materials_unlit",
	"KHR_materials_sheen",
	"KHR_materials_anisotropy",
	"KHR_materials_iridescence",
	"KHR_materials_transmission",
	"KHR_materials_volume",
	"KHR_lights_punctual",
	"KHR_materials_variants",
	"KHR_materials_ior",
	"KHR_materials_emissive_strength",
	"KHR_mesh_quantization",
	"EXT_meshopt_compression",
	"EXT_texture_webp",
}

@(private = "file")
check_required_extensions :: proc(root: json.Object) -> assets.Asset_Error {
	required_value, present := field(root, "extensionsRequired")
	if !present {
		return .None
	}

	required, required_ok := as_array(required_value)
	if !required_ok {
		return .MalformedGltf
	}
	for entry in required {
		name, name_ok := entry.(json.String)
		if !name_ok {
			return .MalformedGltf
		}
		if !slice.contains(SUPPORTED_EXTENSIONS[:], string(name)) {
			return .UnsupportedGltf
		}
	}
	return .None
}

// Visits the scene twice: pass 0 records joint world matrices everywhere in
// the graph, pass 1 appends geometry. A mesh node may be visited before its
// joint children, so skinning cannot rely on single-pass ordering.
@(private = "file")
visit_scene_roots :: proc(state: ^Build_State, roots: json.Array) -> assets.Asset_Error {
	for pass in 0 ..< 2 {
		state.skip_meshes = pass == 0
		for value in roots {
			root_index, ok := gltf_int(value)
			if !ok {
				return .MalformedGltf
			}
			visit_node(state, root_index, vmath.identity(), 0) or_return
		}
	}
	return .None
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
	if ext_err := check_required_extensions(root); ext_err != .None {
		return {}, ext_err
	}

	buffers_err := resolve_buffers(doc, bin_data)
	if buffers_err != .None {
		return {}, buffers_err
	}
	if views_err := decode_meshopt_views(doc); views_err != .None {
		return {}, views_err
	}
	state := Build_State {
		doc      = doc,
		node_rig = -1,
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
	if visit_err := visit_scene_roots(&state, roots); visit_err != .None {
		build_destroy(&state)
		return {}, visit_err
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

// Textures are built on several threads that share `allocator`, so it must be
// thread safe, as the default heap is.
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
		for part in submeshes^[i].parts {
			delete(part.morph_weights_static)
			if part.rig_owned {
				skin_rig_destroy(part.rig)
			}
		}
		delete(submeshes^[i].parts)
	}
	delete(submeshes^)
}
