package document

// KHR_draco_mesh_compression. A compressed primitive's attribute and index
// accessors have no bytes of their own: they are decoded ahead of the scene into
// buffers that stand in for them, so primitives are built as usual.

import "core:encoding/json"
import "core:time"
import "src:asset"
import "src:gltf/draco"
import "src:logs"

// What an accessor declares.
@(private = "file")
Declared :: struct {
	component_type, component_size, components, count: int,
}

// Records in doc.decoded_accessors the buffer of every compressed accessor.
decode_draco_primitives :: proc(doc: ^Doc) -> asset.Error {
	meshes_value, has_meshes := doc.root["meshes"]
	if !has_meshes {
		return .None
	}

	meshes, is_array := (meshes_value).(json.Array)
	if !is_array {
		return asset.fail(.Gltf, .MalformedGltf, "top level \"meshes\" is not an array")
	}

	doc.decoded_accessors = make(map[int]int, doc_scratch_allocator(doc))
	start := time.tick_now()
	first_buffer := len(doc.buffers)
	primitive_count := 0
	for index in 0 ..< len(meshes) {
		gltf_mesh := object_at(meshes, index) or_return
		primitives := array_field(gltf_mesh, "primitives") or_return
		for at in 0 ..< len(primitives) {
			primitive := object_at(primitives, at) or_return
			extensions_value := primitive["extensions"] or_continue
			extensions, extensions_ok := (extensions_value).(json.Object)
			if !extensions_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"mesh %d, primitive %d: \"extensions\" is not an object",
					index,
					at,
				)
			}

			compression_value := extensions["KHR_draco_mesh_compression"] or_continue
			compression, compression_ok := (compression_value).(json.Object)
			if !compression_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"mesh %d, primitive %d: KHR_draco_mesh_compression is not an object",
					index,
					at,
				)
			}
			if draco_err := decode_primitive(doc, primitive, compression); draco_err != .None {
				logs.debug(.Gltf, "in the Draco data of mesh %d, primitive %d", index, at)
				return draco_err
			}
			primitive_count += 1
		}
	}
	if primitive_count > 0 {
		decoded_bytes := 0
		for buffer in doc.buffers[first_buffer:] {
			decoded_bytes += len(buffer.data)
		}
		logs.debug(
			.Gltf,
			"decoded %d Draco primitives into %d accessors, %.2f MB, in %.1f ms",
			primitive_count,
			len(doc.buffers) - first_buffer,
			f64(decoded_bytes) / (1 << 20),
			time.duration_milliseconds(time.tick_since(start)),
		)
	}
	return .None
}

@(private = "file")
decode_primitive :: proc(doc: ^Doc, primitive, compression: json.Object) -> asset.Error {
	// Strips are allowed by the extension, but no encoder is known to write them.
	if mode := int_field(primitive, "mode", 4) or_return; mode != 4 {
		return asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"Draco primitive has mode %d, only 4 (triangles) is supported",
			mode,
		)
	}

	data := view_bytes(doc, int_field(compression, "bufferView", -1) or_return) or_return
	mesh := draco.decode(raw_data(data), len(data))
	if mesh == nil {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"Draco could not decode %d bytes as a triangle mesh",
			len(data),
		)
	}

	defer draco.free(mesh)
	points := int(draco.points(mesh))
	ids_value, has_ids := compression["attributes"]
	attributes_value, has_attributes := primitive["attributes"]
	if !has_ids || !has_attributes {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"Draco primitive needs \"attributes\" in the extension (present: %v) and in the primitive (present: %v)",
			has_ids,
			has_attributes,
		)
	}

	ids, ids_ok := (ids_value).(json.Object)
	attributes, attributes_ok := (attributes_value).(json.Object)
	if !ids_ok || !attributes_ok {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"Draco \"attributes\" must be objects in the extension (is one: %v) and in the primitive (is one: %v)",
			ids_ok,
			attributes_ok,
		)
	}
	for name in ids {
		accessor := int_field(attributes, name, -1) or_return
		id := int_field(ids, name, -1) or_return
		declared, declared_err := declared_accessor(doc, accessor)
		if declared_err != .None {
			logs.debug(
				.Gltf,
				"in Draco attribute %q, accessor %d (-1 is missing from the primitive)",
				name,
				accessor,
			)
			return declared_err
		}
		if id < 0 || declared.count != points {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"Draco attribute %q: id %d must be 0 or more, and accessor %d has count %d, must be the %d decoded points",
				name,
				id,
				accessor,
				declared.count,
				points,
			)
		}
		if accessor in doc.decoded_accessors {
			continue
		}
		if !draco_buffer_fits(points, declared.components * declared.component_size) {
			return asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"Draco attribute %q: %d points decode to more than %d bytes",
				name,
				points,
				MAX_DRACO_BYTES,
			)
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
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"Draco attribute %q: id %d could not be read as componentType %d with %d components",
				name,
				id,
				declared.component_type,
				declared.components,
			)
		}
		add_decoded(doc, accessor, values)
	}
	return decode_indices(doc, mesh, int_field(primitive, "indices", -1) or_return)
}

// The most one decoded Draco buffer may take; a small stream can declare far more.
MAX_DRACO_BYTES :: 1 << 29

// Whether `count` elements of `size` bytes stay within MAX_DRACO_BYTES.
draco_buffer_fits :: proc(count, size: int) -> bool {
	return count >= 0 && size > 0 && count <= MAX_DRACO_BYTES / size
}

@(private = "file")
decode_indices :: proc(doc: ^Doc, mesh: ^draco.Mesh, accessor: int) -> asset.Error {
	declared, declared_err := declared_accessor(doc, accessor)
	if declared_err != .None {
		logs.debug(.Gltf, "in the Draco indices, accessor %d (-1 is missing)", accessor)
		return declared_err
	}

	count := int(draco.faces(mesh)) * 3
	if declared.count != count || declared.components != 1 {
		return asset.fail(
			.Gltf,
			.MalformedGltf,
			"Draco index accessor %d has %d elements of %d components, must be %d elements of 1",
			accessor,
			declared.count,
			declared.components,
			count,
		)
	}
	if accessor in doc.decoded_accessors {
		return .None
	}
	// The u32 indices the decoder writes are the larger of the two buffers.
	if !draco_buffer_fits(count, size_of(u32)) {
		return asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"Draco index accessor %d: %d indices decode to more than %d bytes",
			accessor,
			count,
			MAX_DRACO_BYTES,
		)
	}

	scratch := doc_scratch_allocator(doc)
	indices := make([]u32, count, scratch)
	draco.indices(mesh, raw_data(indices))
	values := make([]byte, count * declared.component_size, scratch)
	for index, i in indices {
		switch declared.component_type {
		case 5121:
			if index > 0xFF {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"Draco index accessor %d: index %d at position %d is above 255, the limit of componentType 5121",
					accessor,
					index,
					i,
				)
			}
			values[i] = u8(index)
		case 5123:
			if index > 0xFFFF {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"Draco index accessor %d: index %d at position %d is above 65535, the limit of componentType 5123",
					accessor,
					index,
					i,
				)
			}
			(^u16le)(raw_data(values[i * 2:]))^ = u16le(index)
		case 5125:
			(^u32le)(raw_data(values[i * 4:]))^ = u32le(index)
		case:
			return asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"Draco index accessor %d: componentType %d is not one of 5121, 5123, 5125",
				accessor,
				declared.component_type,
			)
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
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"Draco bufferView %d: %d bytes from offset %d must be at least 1 and fit in a buffer of %d bytes",
			view_index,
			length,
			offset,
			len(data),
		)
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
		return {}, asset.fail(.Gltf, .MalformedGltf, "Draco accessor %d: componentType %d is not one of 5120 to 5123, 5125, 5126 (-1 is missing)", index, declared.component_type)
	}

	type_value, has_type := accessor["type"]
	type_name, is_string := type_value.(json.String)
	if !has_type || !is_string {
		return {}, asset.fail(.Gltf, .MalformedGltf, "Draco accessor %d: \"type\" must be a string (present: %v)", index, has_type)
	}

	type_index, type_found := name_value(ACCESSOR_TYPE_NAMES[:], string(type_name))
	if !type_found {
		return {}, asset.fail(.Gltf, .MalformedGltf, "Draco accessor %d: type %q is not one of SCALAR, VEC2, VEC3, VEC4", index, type_name)
	}

	declared.components = type_index + 1
	declared.count = int_field(accessor, "count", -1) or_return
	return declared, .None
}
