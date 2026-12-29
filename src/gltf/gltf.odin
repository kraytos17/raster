package gltf

import "base:runtime"
import "core:encoding/json"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:time"
import "src:asset"
import "src:logs"
import "src:mesh"
import "src:vmath"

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
GLB_Header :: struct #packed {
	magic:   [4]u8,
	version: u32le,
	length:  u32le,
}

@(private)
Chunk_Type :: enum u32le {
	JSON = 0x4E4F534A,
	BIN  = 0x004E4942,
}

@(private)
GLB_Chunk_Header :: struct #packed {
	length: u32le,
	type:   Chunk_Type,
}

@(private)
parse_container :: proc(
	data: []byte,
	base_directory: string,
	allocator := context.allocator,
) -> (
	^Doc,
	[]byte,
	asset.Error,
) {
	json_data := data
	bin_data: []byte
	is_glb := false
	if len(data) >= 4 && string(data[:4]) == "glTF" {
		is_glb = true
		if len(data) < 12 {
			return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB header: file is %d bytes, at least 12 are needed", len(data))
		}

		header := (^GLB_Header)(raw_data(data))
		version := u32(header.version)
		length := u32(header.length)
		if version != 2 || length < 12 || int(length) > len(data) {
			return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB header: version %d, length %d bytes in a file of %d; allowed is version 2, length from 12 to the file size", version, length, len(data))
		}

		end := int(length)
		offset := 12
		seen_json := false
		for offset < end {
			if offset + 8 > end {
				return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB chunk at byte %d: its 8 byte header runs past the end at byte %d", offset, end)
			}

			chunk_header := (^GLB_Chunk_Header)(raw_data(data[offset:]))
			chunk_length := int(chunk_header.length)
			chunk_type := chunk_header.type
			if offset + 8 + chunk_length > end {
				return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB chunk at byte %d: %d bytes of data run past the end at byte %d", offset, chunk_length, end)
			}

			chunk := data[offset + 8:offset + 8 + chunk_length]
			if !seen_json {
				if chunk_type != .JSON {
					return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB chunk at byte %d: first chunk has type 0x%08x, it must be JSON (0x4e4f534a)", offset, u32(chunk_type))
				}

				json_data = chunk
				seen_json = true
			} else if chunk_type == .BIN && bin_data == nil {
				bin_data = chunk
			} else {
				logs.debug(
					.Gltf,
					"GLB chunk at byte %d: type 0x%08x, %d bytes, skipped",
					offset,
					u32(chunk_type),
					chunk_length,
				)
			}
			offset += 8 + chunk_length
		}
		if !seen_json {
			return nil, nil, asset.fail(.Gltf, .MalformedGltf, "GLB has no JSON chunk, its length is only %d bytes", end)
		}
	}

	doc := new(Doc, allocator)
	if arena_err := vmem.arena_init_growing(&doc.arena); arena_err != nil {
		free(doc, allocator)
		return nil, nil, asset.fail(.Gltf, .AllocationFailed, "no memory for the document's arena: %v", arena_err)
	}
	doc.allocator = allocator
	doc.base_directory = base_directory
	doc.is_glb = is_glb

	root_value, parse_err := json.parse_bytes(json_data, .JSON, false, vmem.arena_allocator(&doc.arena))
	if parse_err != nil {
		doc_destroy(doc)
		return nil, nil, asset.fail(.Gltf, .MalformedGltf, "JSON of %d bytes does not parse: %v", len(json_data), parse_err)
	}

	root, root_ok := (root_value).(json.Object)
	if !root_ok {
		doc_destroy(doc)
		return nil, nil, asset.fail(.Gltf, .MalformedGltf, "JSON root of %d bytes is not an object", len(json_data))
	}
	doc.root = root
	doc.variant_count = count_variants(root)
	doc.declared = declared_extensions(root)
	return doc, bin_data, .None
}

// Extensions this loader supports; a document may require or use any of them.
Extension :: enum u8 {
	Clearcoat,
	Texture_Transform,
	Specular,
	Retroreflection,
	Unlit,
	Sheen,
	Anisotropy,
	Iridescence,
	Transmission,
	Volume,
	Lights_Punctual,
	Materials_Variants,
	Ior,
	Emissive_Strength,
	Mesh_Quantization,
	Meshopt,
	Texture_WebP,
	Draco,
	Texture_Basisu,
	// Who made the file and under what licence: nothing to draw.
	Xmp,
	Xmp_Json_Ld,
}

@(private, rodata)
EXTENSION_NAMES := [Extension]string {
	.Clearcoat          = "KHR_materials_clearcoat",
	.Texture_Transform  = "KHR_texture_transform",
	.Specular           = "KHR_materials_specular",
	.Retroreflection    = "KHR_materials_retroreflection",
	.Unlit              = "KHR_materials_unlit",
	.Sheen              = "KHR_materials_sheen",
	.Anisotropy         = "KHR_materials_anisotropy",
	.Iridescence        = "KHR_materials_iridescence",
	.Transmission       = "KHR_materials_transmission",
	.Volume             = "KHR_materials_volume",
	.Lights_Punctual    = "KHR_lights_punctual",
	.Materials_Variants = "KHR_materials_variants",
	.Ior                = "KHR_materials_ior",
	.Emissive_Strength  = "KHR_materials_emissive_strength",
	.Mesh_Quantization  = "KHR_mesh_quantization",
	.Meshopt            = "EXT_meshopt_compression",
	.Texture_WebP       = "EXT_texture_webp",
	.Draco              = "KHR_draco_mesh_compression",
	.Texture_Basisu     = "KHR_texture_basisu",
	.Xmp                = "KHR_xmp",
	.Xmp_Json_Ld        = "KHR_xmp_json_ld",
}

@(private)
extension_from_name :: proc(name: string) -> (Extension, bool) {
	index, found := name_value(slice.enumerated_array(&EXTENSION_NAMES), name)
	return Extension(index), found
}

// Extensions the document declares in extensionsUsed or -Required.
@(private)
declared_extensions :: proc(root: json.Object) -> bit_set[Extension; u32] {
	declared: bit_set[Extension; u32]
	for key in ([2]string{"extensionsUsed", "extensionsRequired"}) {
		value := root[key] or_continue
		list := (value).(json.Array) or_continue
		for entry in list {
			if text, is_string := entry.(json.String); is_string {
				if ext, known := extension_from_name(string(text)); known {
					declared += {ext}
				}
			}
		}
	}
	return declared
}

@(private = "file")
check_required_extensions :: proc(root: json.Object) -> asset.Error {
	required_value, present := root["extensionsRequired"]
	if !present {
		return .None
	}

	required, required_ok := (required_value).(json.Array)
	if !required_ok {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"extensionsRequired is %s, it must be an array",
			kind_name(required_value),
		)
	}
	for entry in required {
		name, name_ok := entry.(json.String)
		if !name_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"extensionsRequired has an entry that is %s, all must be strings",
				kind_name(entry),
			)
		}
		if _, known := extension_from_name(string(name)); !known {
			return asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"the file requires extension %q, which this loader does not support",
				name,
			)
		}
	}
	return .None
}
// Extensions a file uses but does not require: it loads, but may look different.
@(private = "file")
warn_unsupported_extensions :: proc(root: json.Object) {
	used_value, present := root["extensionsUsed"]
	if !present {
		return
	}

	used, used_ok := (used_value).(json.Array)
	if !used_ok {
		logs.warn(.Gltf, "extensionsUsed is %s, not an array, ignored", kind_name(used_value))
		return
	}
	for entry in used {
		name, name_ok := entry.(json.String)
		if !name_ok {
			logs.warn(.Gltf, "extensionsUsed has an entry that is %s, ignored", kind_name(entry))
			continue
		}
		if _, known := extension_from_name(string(name)); !known {
			logs.warn(.Gltf, "extension %q is not supported, the model may look different", name)
		}
	}
}

// The loader reads normal maps at full strength only.
@(private = "file")
warn_ignored_normal_scale :: proc(root: json.Object) {
	materials_value, _ := root["materials"]
	materials, _ := (materials_value).(json.Array)
	for value, index in materials {
		material := (value).(json.Object) or_continue
		info_value := material["normalTexture"] or_continue
		info := (info_value).(json.Object) or_continue
		scale_value := info["scale"] or_continue
		scale := float(scale_value) or_continue
		if scale != 1 {
			logs.info(
				.Material,
				"material %d: normalTexture scale %.2f is ignored, 1 is used",
				index,
				scale,
			)
		}
	}
}

// Visits the scene twice: pass 0 records joint world matrices everywhere in
// the graph, pass 1 appends geometry. A mesh node may be visited before its
// joint children, so skinning cannot rely on single-pass ordering.
@(private = "file")
visit_scene_roots :: proc(state: ^Build_State, roots: json.Array) -> asset.Error {
	for pass in 0 ..< 2 {
		state.skip_meshes = pass == 0
		slice.fill(state.visited[:], false)
		for value in roots {
			root_index, ok := gltf_int(value)
			if !ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"scene nodes: an entry is %s (numeric value %v), it must be a whole node index",
					kind_name(value),
					float(value) or_else 0,
				)
			}
			visit_node(state, root_index, vmath.IDENTITY, 0) or_return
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
	doc, bin_data := parse_container(data, base_directory, allocator) or_return

	defer doc_destroy(doc)
	root := doc.root
	if ext_err := check_required_extensions(root); ext_err != .None {
		return {}, ext_err
	}
	warn_unsupported_extensions(root)
	warn_ignored_normal_scale(root)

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

	scene_err := build_scene(&state, root, allocator, authored_camera, lights, variant_names)
	if scene_err != .None {
		return {}, scene_err
	}
	if len(state.needs_normals) > 0 {
		mesh.fill_missing_normals(&state.mesh, state.needs_normals[:])
	}
	if state.any_tangent_missing {
		logs.debug(
			.Gltf,
			"some primitives have no tangents, computing them for %d vertices",
			len(state.mesh.positions),
		)
		if len(state.mesh.tangents) > 0 {
			clear(&state.mesh.tangents)
		}

		state.any_tangent_missing = false
		mesh.compute_tangent_frames(&state.mesh)
	}

	delete(state.needs_normals)
	delete(state.path)
	delete(state.visited)
	delete(state.node_worlds)
	sub_list := build_submeshes(&state, doc, allocator) or_return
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
	start := time.tick_now()
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, asset.fail(.Gltf, .FileNotFound, "cannot read %q: %v", path, read_err)
	}

	defer delete(data, allocator)
	directory := filepath.dir(path)
	if len(directory) == 0 {
		directory = "."
	}
	submeshes, err = parse(data, directory, allocator, authored_camera, lights, variant_names)
	if err != .None {
		logs.debug(.Gltf, "while loading %q, %.2f MB", path, f64(len(data)) / (1 << 20))
		return submeshes, err
	}

	triangles := 0
	for &sub in submeshes {
		triangles += len(sub.mesh.indices) / 3
	}
	logs.debug(
		.Gltf,
		"loaded %q: %.2f MB, %d submeshes, %d triangles, %.1f ms",
		path,
		f64(len(data)) / (1 << 20),
		len(submeshes),
		triangles,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return submeshes, .None
}

@(private)
build_scene :: proc(
	state: ^Build_State,
	root: json.Object,
	allocator: runtime.Allocator,
	authored_camera: ^Authored_Camera,
	lights: ^[dynamic]Light,
	variant_names: ^[dynamic]string,
) -> (err: asset.Error) {
	defer if err != .None {
		build_destroy(state)
	}
	nodes_array := array_field(state.doc.root, "nodes") or_return

	state.nodes = nodes_array
	state.visited = make([dynamic]bool, len(nodes_array), allocator)
	state.node_worlds = make([dynamic]vmath.Mat4, len(nodes_array), allocator)
	for &node_world in state.node_worlds {
		node_world = vmath.IDENTITY
	}

	skins_array, skins_err := array_field(state.doc.root, "skins")
	if skins_err != .None {
		logs.warn(.Gltf, "skins cannot be read, the model loads without skins and animations")
	}
	has_anims_field := false
	if anims_value, has_anims := state.doc.root["animations"]; has_anims {
		_, anims_is_array := (anims_value).(json.Array)
		has_anims_field = anims_is_array
		if !anims_is_array {
			logs.warn(
				.Gltf,
				"animations is %s, not an array, so nothing is animated",
				kind_name(anims_value),
			)
		}
	}
	if skins_err == .None && (len(skins_array) > 0 || has_anims_field) {
		if rig_err := build_rigs(state, nodes_array, skins_array, allocator); rig_err != .None {
			return rig_err
		}
	}

	state.bind = make(#soa[dynamic]Bind_Vertex, 0, 64, allocator)
	state.skin = make(#soa[dynamic]Skin_Vertex, 0, 64, allocator)
	state.morph = make(#soa[dynamic]Morph_Delta, 0, 64, allocator)

	state.mesh.positions = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.mesh.colors = make([dynamic]vmath.Vec4, 0, 64, allocator)
	state.mesh.normals = make([dynamic]vmath.Vec3, 0, 64, allocator)
	state.mesh.uvs = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.mesh.uv1s = make([dynamic]vmath.Vec2, 0, 64, allocator)
	state.mesh.indices = make([dynamic]u32, 0, 64, allocator)
	state.path = make([dynamic]int, 0, 16, allocator)
	state.records = make([dynamic]Prim_Record, 0, 16, allocator)
	scene_index := int_field(root, "scene", 0) or_return

	scenes := array_field(root, "scenes") or_return
	if len(scenes) == 0 {
		return asset.fail(.Gltf, .MalformedGltf, "scenes is missing or empty, at least one scene is needed")
	}

	scene_obj, scene_obj_err := object_at(scenes, scene_index)
	if scene_obj_err != .None {
		logs.debug(.Gltf, "in scene %d of %d, the one to show", scene_index, len(scenes))
		return scene_obj_err
	}

	roots := array_field(scene_obj, "nodes") or_return
	if visit_err := visit_scene_roots(state, roots); visit_err != .None {
		return visit_err
	}

	state.skip_meshes = false
	if authored_camera != nil {
		cam_err := extract_authored_camera(state, roots, authored_camera)
		if cam_err != .None {
			return cam_err
		}
	}
	if lights != nil {
		lights_err := collect_lights(state, roots, lights)
		if lights_err != .None {
			return lights_err
		}
	}
	if variant_names != nil {
		names_err := extract_variant_names(state, variant_names)
		if names_err != .None {
			return names_err
		}
	}
	if len(state.mesh.indices) == 0 {
		return asset.fail(.Gltf, .EmptyMesh, "scene %d with %d root nodes has no triangles to draw", scene_index, len(roots))
	}
	return .None
}
