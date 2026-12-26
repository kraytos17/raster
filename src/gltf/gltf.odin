package gltf

import "core:encoding/json"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "src:asset"
import "src:mesh"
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
	asset.Error,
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
	"KHR_draco_mesh_compression",
	"KHR_texture_basisu",
}

@(private = "file")
check_required_extensions :: proc(root: json.Object) -> asset.Error {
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
visit_scene_roots :: proc(state: ^Build_State, roots: json.Array) -> asset.Error {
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

// Everything returned is allocated with `allocator`; free it with
// destroy and the same allocator.
parse :: proc(
	data: []byte,
	base_directory: string,
	allocator := context.allocator,
	authored_camera: ^Authored_Camera = nil,
	lights: ^[dynamic]Light = nil,
	variant_names: ^[dynamic]string = nil,
) -> (
	submeshes: [dynamic]Submesh,
	err: asset.Error,
) {
	// Helpers here and below allocate and free with context.allocator.
	context.allocator = allocator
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
	if draco_err := decode_draco_primitives(doc); draco_err != .None {
		return {}, draco_err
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
		mesh.compute_tangent_frames(&state.mesh)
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
	err: asset.Error,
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
	return parse(data, directory, allocator, authored_camera, lights, variant_names)
}
