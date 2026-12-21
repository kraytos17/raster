package gltf

import json "core:encoding/json"
import "src:assets"

@(private)
sparse_override_data :: proc(
	doc: ^Doc,
	accessor_index: int,
	elem_size: int,
) -> (
	indices: []u32,
	values: []byte,
	err: assets.Asset_Error,
) {
	accessors, acc_err := array_field(doc.root, "accessors")
	if acc_err != .None {
		return nil, nil, acc_err
	}

	accessor, obj_err := object_at(accessors, accessor_index)
	if obj_err != .None {
		return nil, nil, obj_err
	}

	sparse_value, has_sparse := field(accessor, "sparse")
	if !has_sparse {
		return nil, nil, .None
	}

	sparse, sparse_ok := as_object(sparse_value)
	if !sparse_ok {
		return nil, nil, .MalformedGltf
	}

	count, count_err := int_field(sparse, "count", -1)
	if count_err != .None {
		return nil, nil, count_err
	}
	if count < 0 {
		return nil, nil, .MalformedGltf
	}
	if count == 0 {
		return nil, nil, .None
	}

	indices_value, has_indices := field(sparse, "indices")
	values_value, has_values := field(sparse, "values")
	indices_obj, indices_ok := as_object(indices_value)
	values_obj, values_ok := as_object(values_value)
	if !has_indices || !has_values || !indices_ok || !values_ok {
		return nil, nil, .MalformedGltf
	}

	idx_type, idx_type_err := int_field(indices_obj, "componentType", -1)
	if idx_type_err != .None {
		return nil, nil, idx_type_err
	}

	idx_size: int
	switch idx_type {
	case 5121:
		idx_size = 1
	case 5123:
		idx_size = 2
	case 5125:
		idx_size = 4
	case:
		return nil, nil, .MalformedGltf
	}

	views, views_err := array_field(doc.root, "bufferViews")
	if views_err != .None {
		return nil, nil, views_err
	}

	resolve_view :: proc(
		doc: ^Doc,
		views: json.Array,
		obj: json.Object,
	) -> (
		data: []byte,
		offset: int,
		err: assets.Asset_Error,
	) {
		view_index, view_err := int_field(obj, "bufferView", -1)
		if view_err != .None {
			return nil, 0, view_err
		}
		if view_index < 0 {
			return nil, 0, .MalformedGltf
		}

		view, view_obj_err := object_at(views, view_index)
		if view_obj_err != .None {
			return nil, 0, view_obj_err
		}

		buffer_index, buffer_err := int_field(view, "buffer", -1)
		if buffer_err != .None {
			return nil, 0, buffer_err
		}
		if buffer_index < 0 || buffer_index >= len(doc.buffers) {
			return nil, 0, .MalformedGltf
		}

		view_offset, _ := int_field(view, "byteOffset", 0)
		byte_offset, _ := int_field(obj, "byteOffset", 0)
		offset = view_offset + byte_offset
		if offset < 0 {
			return nil, 0, .MalformedGltf
		}
		return doc.buffers[buffer_index].data, offset, .None
	}

	idx_data, idx_off, idx_res_err := resolve_view(doc, views, indices_obj)
	if idx_res_err != .None {
		return nil, nil, idx_res_err
	}

	val_data, val_off, val_res_err := resolve_view(doc, views, values_obj)
	if val_res_err != .None {
		return nil, nil, val_res_err
	}
	if u64(idx_off) + u64(count) * u64(idx_size) > u64(len(idx_data)) {
		return nil, nil, .MalformedGltf
	}
	if u64(val_off) + u64(count) * u64(elem_size) > u64(len(val_data)) {
		return nil, nil, .MalformedGltf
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
