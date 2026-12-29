package gltf

import "core:encoding/json"
import "src:asset"
import "src:logs"

@(private)
sparse_override_data :: proc(
	doc: ^Doc,
	accessor_index: int,
	elem_size: int,
) -> (
	indices: []u32,
	values: []byte,
	err: asset.Error,
) {
	accessors := array_field(doc.root, "accessors") or_return

	accessor := object_at(accessors, accessor_index) or_return

	sparse_value, has_sparse := accessor["sparse"]
	if !has_sparse {
		return nil, nil, .None
	}

	sparse, sparse_ok := (sparse_value).(json.Object)
	if !sparse_ok {
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: \"sparse\" is not an object",
			accessor_index,
		)
	}

	count := int_field(sparse, "count", -1) or_return
	if count < 0 {
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: sparse count %d must be 0 or more (-1 is missing)",
			accessor_index,
			count,
		)
	}
	if count == 0 {
		return nil, nil, .None
	}

	indices_value, has_indices := sparse["indices"]
	values_value, has_values := sparse["values"]
	indices_obj, indices_ok := (indices_value).(json.Object)
	values_obj, values_ok := (values_value).(json.Object)
	if !has_indices || !has_values || !indices_ok || !values_ok {
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: sparse needs two objects: indices (present %v, object %v), values (present %v, object %v)",
			accessor_index,
			has_indices,
			indices_ok,
			has_values,
			values_ok,
		)
	}

	idx_type := int_field(indices_obj, "componentType", -1) or_return

	idx_size: int
	switch idx_type {
	case 5121:
		idx_size = 1
	case 5123:
		idx_size = 2
	case 5125:
		idx_size = 4
	case:
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: componentType %d of the sparse indices is not one of 5121, 5123, 5125",
			accessor_index,
			idx_type,
		)
	}

	views := array_field(doc.root, "bufferViews") or_return

	resolve_view :: proc(
		doc: ^Doc,
		views: json.Array,
		obj: json.Object,
	) -> (
		data: []byte,
		offset: int,
		err: asset.Error,
	) {
		view_index := int_field(obj, "bufferView", -1) or_return
		if view_index < 0 {
			return nil, 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"sparse data: bufferView %d must be 0 or more and below %d (-1 is missing)",
				view_index,
				len(views),
			)
		}

		view := object_at(views, view_index) or_return

		buffer_index, view_offset := view_source(doc, view_index, view) or_return

		byte_offset, offset_err := int_field(obj, "byteOffset", 0)
		if offset_err != .None {
			logs.warn(
				.Gltf,
				"sparse data in bufferView %d: byteOffset is not a whole number, reading from 0 instead",
				view_index,
			)
		}
		offset = view_offset + byte_offset
		if offset < 0 {
			return nil, 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"sparse data: byte offset %d in bufferView %d (view %d + sparse %d) must not be negative",
				offset,
				view_index,
				view_offset,
				byte_offset,
			)
		}
		return doc.buffers[buffer_index].data, offset, .None
	}

	idx_data, idx_off, idx_res_err := resolve_view(doc, views, indices_obj)
	if idx_res_err != .None {
		logs.debug(.Gltf, "in the sparse indices of accessor %d", accessor_index)
		return nil, nil, idx_res_err
	}

	val_data, val_off, val_res_err := resolve_view(doc, views, values_obj)
	if val_res_err != .None {
		logs.debug(.Gltf, "in the sparse values of accessor %d", accessor_index)
		return nil, nil, val_res_err
	}
	if u64(idx_off) + u64(count) * u64(idx_size) > u64(len(idx_data)) {
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: %d sparse indices of %d bytes from offset %d do not fit in a buffer of %d bytes",
			accessor_index,
			count,
			idx_size,
			idx_off,
			len(idx_data),
		)
	}
	if u64(val_off) + u64(count) * u64(elem_size) > u64(len(val_data)) {
		return nil, nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: %d sparse values of %d bytes from offset %d do not fit in a buffer of %d bytes",
			accessor_index,
			count,
			elem_size,
			val_off,
			len(val_data),
		)
	}

	indices = make([]u32, count, doc_scratch_allocator(doc))
	for i in 0 ..< count {
		at := idx_off + i * idx_size
		switch idx_type {
		case 5121:
			indices[i] = u32(idx_data[at])
		case 5123:
			indices[i] = u32(read_u16(idx_data, at))
		case 5125:
			indices[i] = read_u32(idx_data, at)
		}
	}
	return indices, val_data[val_off:val_off + count * elem_size], .None
}
