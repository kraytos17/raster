package gltf

// KHR_draco_mesh_compression. A compressed primitive's attribute and index
// accessors have no bytes of their own: they are decoded ahead of the scene into
// buffers that stand in for them, so primitives are built as usual.

import "core:encoding/json"
import "src:asset"
import "src:gltf/draco"

// What an accessor declares.
@(private = "file")
Declared :: struct {
	component_type, component_size, components, count: int,
}

// Records in doc.decoded_accessors the buffer of every compressed accessor.
@(private)
decode_draco_primitives :: proc(doc: ^Doc) -> asset.Error {
	meshes_value, has_meshes := field(doc.root, "meshes")
	if !has_meshes {
		return .None
	}

	meshes, is_array := as_array(meshes_value)
	if !is_array {
		return .MalformedGltf
	}

	doc.decoded_accessors = make(map[int]int, doc_scratch_allocator(doc))
	for index in 0 ..< len(meshes) {
		gltf_mesh := object_at(meshes, index) or_return
		primitives := array_field(gltf_mesh, "primitives") or_return
		for at in 0 ..< len(primitives) {
			primitive := object_at(primitives, at) or_return
			extensions_value := field(primitive, "extensions") or_continue
			extensions, extensions_ok := as_object(extensions_value)
			if !extensions_ok {
				return .MalformedGltf
			}

			compression_value := field(extensions, "KHR_draco_mesh_compression") or_continue
			compression, compression_ok := as_object(compression_value)
			if !compression_ok {
				return .MalformedGltf
			}

			decode_primitive(doc, primitive, compression) or_return
		}
	}
	return .None
}

@(private = "file")
decode_primitive :: proc(doc: ^Doc, primitive, compression: json.Object) -> asset.Error {
	// Strips are allowed by the extension, but no encoder is known to write them.
	if mode := int_field(primitive, "mode", 4) or_return; mode != 4 {
		return .UnsupportedGltf
	}

	data := view_bytes(doc, int_field(compression, "bufferView", -1) or_return) or_return
	mesh := draco.decode(raw_data(data), len(data))
	if mesh == nil {
		return .MalformedGltf
	}

	defer draco.free(mesh)
	points := int(draco.points(mesh))
	ids_value, has_ids := field(compression, "attributes")
	attributes_value, has_attributes := field(primitive, "attributes")
	if !has_ids || !has_attributes {
		return .MalformedGltf
	}

	ids, ids_ok := as_object(ids_value)
	attributes, attributes_ok := as_object(attributes_value)
	if !ids_ok || !attributes_ok {
		return .MalformedGltf
	}
	for name in ids {
		accessor := int_field(attributes, name, -1) or_return
		id := int_field(ids, name, -1) or_return
		declared := declared_accessor(doc, accessor) or_return
		if id < 0 || declared.count != points {
			return .MalformedGltf
		}
		if accessor in doc.decoded_accessors {
			continue
		}

		values := make(
			[]byte,
			points * declared.components * declared.component_size,
			doc_scratch_allocator(doc),
		)
		if !draco.attribute(
			mesh,
			u32(id),
			i32(declared.component_type),
			u32(declared.components),
			raw_data(values),
		) {
			return .MalformedGltf
		}
		add_decoded(doc, accessor, values)
	}
	return decode_indices(doc, mesh, int_field(primitive, "indices", -1) or_return)
}

@(private = "file")
decode_indices :: proc(doc: ^Doc, mesh: ^draco.Mesh, accessor: int) -> asset.Error {
	declared := declared_accessor(doc, accessor) or_return
	count := int(draco.faces(mesh)) * 3
	if declared.count != count || declared.components != 1 {
		return .MalformedGltf
	}
	if accessor in doc.decoded_accessors {
		return .None
	}

	scratch := doc_scratch_allocator(doc)
	indices := make([]u32, count, scratch)
	draco.indices(mesh, raw_data(indices))
	values := make([]byte, count * declared.component_size, scratch)
	for index, i in indices {
		switch declared.component_type {
		case 5121:
			if index > 0xFF {
				return .MalformedGltf
			}
			values[i] = u8(index)
		case 5123:
			if index > 0xFFFF {
				return .MalformedGltf
			}
			(^u16le)(raw_data(values[i * 2:]))^ = u16le(index)
		case 5125:
			(^u32le)(raw_data(values[i * 4:]))^ = u32le(index)
		case:
			return .UnsupportedGltf
		}
	}

	add_decoded(doc, accessor, values)
	return .None
}

@(private = "file")
add_decoded :: proc(doc: ^Doc, accessor: int, values: []byte) {
	doc.decoded_accessors[accessor] = len(doc.buffers)
	append(&doc.buffers, Buffer_Data{data = values, owned = true})
}

@(private = "file")
view_bytes :: proc(doc: ^Doc, view_index: int) -> (bytes: []byte, err: asset.Error) {
	views := array_field(doc.root, "bufferViews") or_return
	view := object_at(views, view_index) or_return
	buffer, offset := view_source(doc, view_index, view) or_return
	length := int_field(view, "byteLength", -1) or_return
	data := doc.buffers[buffer].data
	if offset < 0 || length <= 0 || offset > len(data) || length > len(data) - offset {
		return nil, .MalformedGltf
	}
	return data[offset:offset + length], .None
}

@(private = "file")
declared_accessor :: proc(doc: ^Doc, index: int) -> (declared: Declared, err: asset.Error) {
	accessors := array_field(doc.root, "accessors") or_return
	accessor := object_at(accessors, index) or_return
	declared.component_type = int_field(accessor, "componentType", -1) or_return
	switch declared.component_type {
	case 5120, 5121:
		declared.component_size = 1
	case 5122, 5123:
		declared.component_size = 2
	case 5125, 5126:
		declared.component_size = 4
	case:
		return {}, .MalformedGltf
	}

	type_value, has_type := field(accessor, "type")
	type_name, is_string := type_value.(json.String)
	if !has_type || !is_string {
		return {}, .MalformedGltf
	}
	switch type_name {
	case "SCALAR":
		declared.components = 1
	case "VEC2":
		declared.components = 2
	case "VEC3":
		declared.components = 3
	case "VEC4":
		declared.components = 4
	case:
		return {}, .MalformedGltf
	}

	declared.count = int_field(accessor, "count", -1) or_return
	return declared, .None
}
