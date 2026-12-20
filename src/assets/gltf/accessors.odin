package gltf

import json "core:encoding/json"
import "core:mem"
import "core:strings"
import "src:assets"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + Loaded_Pbr_Material types. Anything outside the subset is
@(private = "file")
component_size :: proc(component_type: int) -> (int, bool) {
	switch component_type {
	case 5120, 5121:
		return 1, true
	case 5122, 5123:
		return 2, true
	case 5124, 5125, 5126:
		return 4, true
	}
	return 0, false
}

@(private = "file")
component_count :: proc(type_name: string) -> (int, assets.Asset_Error) {
	switch type_name {
	case "SCALAR":
		return 1, .None
	case "VEC2":
		return 2, .None
	case "VEC3":
		return 3, .None
	case "VEC4":
		return 4, .None
	}
	if strings.has_prefix(type_name, "MAT") {
		return 0, .UnsupportedGltf
	}
	return 0, .MalformedGltf
}

@(private = "file")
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

@(private = "file")
accessor_info :: proc(doc: ^Doc, index: int) -> (info: Accessor_Info, err: assets.Asset_Error) {
	arr := array_field(doc.root, "accessors") or_return
	accessor := object_at(arr, index) or_return
	component_type := int_field(accessor, "componentType", -1) or_return
	component_size, size_ok := component_size(component_type)
	if !size_ok {
		return {}, .MalformedGltf
	}

	info.component_type = component_type
	info.component_size = component_size
	type_value, has_type := field(accessor, "type")
	if !has_type {
		return {}, .MalformedGltf
	}

	type_name, is_string := type_value.(json.String)
	if !is_string {
		return {}, .MalformedGltf
	}

	components := component_count(string(type_name)) or_return
	info.components = components
	count := int_field(accessor, "count", -1) or_return
	if count < 1 {
		return {}, .MalformedGltf
	}

	info.count = count
	view_index := int_field(accessor, "bufferView", -1) or_return
	if view_index < 0 {
		if _, has_sparse := field(accessor, "sparse"); !has_sparse {
			return {}, .MalformedGltf
		}

		info.buffer_index = -1
		info.offset = 0
		info.stride = component_size * components
		if normalized_value, present := field(accessor, "normalized"); present {
			normalized, is_bool := normalized_value.(json.Boolean)
			if !is_bool {
				return {}, .MalformedGltf
			}
			info.normalized = bool(normalized)
		}
		return info, .None
	}

	views := array_field(doc.root, "bufferViews") or_return
	view := object_at(views, view_index) or_return
	buffer_index := int_field(view, "buffer", -1) or_return
	if buffer_index < 0 || buffer_index >= len(doc.buffers) {
		return {}, .MalformedGltf
	}

	info.buffer_index = buffer_index
	view_offset, _ := int_field(view, "byteOffset", 0)
	accessor_offset, _ := int_field(accessor, "byteOffset", 0)
	info.offset = view_offset + accessor_offset
	stride_value, has_stride := field(view, "byteStride")
	if has_stride {
		stride, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride <= 0 {
			return {}, .MalformedGltf
		}
		info.stride = stride
	} else {
		info.stride = component_size * components
	}
	if normalized_value, present := field(accessor, "normalized"); present {
		normalized, is_bool := normalized_value.(json.Boolean)
		if !is_bool {
			return {}, .MalformedGltf
		}
		info.normalized = bool(normalized)
	}
	return info, .None
}

@(private = "file")
read_component_f32 :: proc(data: []byte, offset: int, info: Accessor_Info) -> f32 {
	switch info.component_type {
	case 5126:
		return read_f32(data, offset)
	case 5121:
		if !info.normalized {
			return f32(data[offset])
		}
		return f32(data[offset]) / 255
	case 5123:
		if !info.normalized {
			return f32(read_u16(data, offset))
		}
		return f32(read_u16(data, offset)) / 65535
	case 5125:
		return f32(read_u32(data, offset)) / 4294967295
	case 5120:
		value := i8(data[offset])
		if !info.normalized {
			return f32(value)
		}
		return max(f32(value) / 127, -1)
	case 5122:
		value := i16(read_u16(data, offset))
		if !info.normalized {
			return f32(value)
		}
		return max(f32(value) / 32767, -1)
	case 5124:
		value := cast(i32)read_u32(data, offset)
		return max(f32(value) / 2147483647, -1)
	}
	return 0
}

// Shared buffer-bounds pre-check for the accessor decoders: negative offset
// or an end past the buffer is malformed. Arithmetic matches the historical
// inline checks exactly (including count == 0 underflow to a huge end).
@(private = "file")
accessor_in_bounds :: proc(buffer: []byte, offset, count, stride, packed: int) -> bool {
	if offset < 0 {
		return false
	}

	end := u64(offset) + u64(count - 1) * u64(stride) + u64(packed)
	return end <= u64(len(buffer))
}

accessor_f32 :: proc(
	doc: ^Doc,
	index: int,
	raw_integers := false,
) -> (
	values: []f32,
	count: int,
	components: int,
	err: assets.Asset_Error,
) {
	info := accessor_info(doc, index) or_return
	raw_ok := raw_integers && info.component_type >= 5120 && info.component_type <= 5123
	if info.component_type != 5126 && !info.normalized && !raw_ok {
		return nil, 0, 0, .UnsupportedGltf
	}

	packed := info.component_size * info.components
	values = make([]f32, info.count * info.components, doc.allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		if !accessor_in_bounds(buffer, info.offset, info.count, info.stride, packed) {
			delete(values, doc.allocator)
			return nil, 0, 0, .MalformedGltf
		}
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + packed > len(buffer) {
				delete(values, doc.allocator)
				return nil, 0, 0, .MalformedGltf
			}
			for component in 0 ..< info.components {
				values[element * info.components + component] = read_component_f32(
					buffer,
					base + component * info.component_size,
					info,
				)
			}
		}
	}

	sidx, svals, serr := sparse_override_data(doc, index, packed)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, doc.allocator)
				return nil, 0, 0, .MalformedGltf
			}

			dst := int(sidx[i]) * info.components
			for component in 0 ..< info.components {
				values[dst + component] = read_component_f32(
					svals[i * packed:],
					component * info.component_size,
					info,
				)
			}
		}
	}
	return values, info.count, info.components, .None
}

@(private)
accessor_indices :: proc(doc: ^Doc, index: int) -> (values: []u32, err: assets.Asset_Error) {
	info := accessor_info(doc, index) or_return
	if info.components != 1 {
		return nil, .UnsupportedGltf
	}
	switch info.component_type {
	case 5121, 5123, 5125:
	case:
		return nil, .UnsupportedGltf
	}
	if info.normalized {
		return nil, .MalformedGltf
	}

	values = make([]u32, info.count, doc.allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		if !accessor_in_bounds(buffer, info.offset, info.count, info.stride, info.component_size) {
			delete(values, doc.allocator)
			return nil, .MalformedGltf
		}
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + info.component_size > len(buffer) {
				delete(values, doc.allocator)
				return nil, .MalformedGltf
			}
			switch info.component_type {
			case 5121:
				values[element] = u32(buffer[base])
			case 5123:
				values[element] = u32(read_u16(buffer, base))
			case 5125:
				values[element] = read_u32(buffer, base)
			}
		}
	}

	sidx, svals, serr := sparse_override_data(doc, index, info.component_size)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, doc.allocator)
				return nil, .MalformedGltf
			}

			at := i * info.component_size
			switch info.component_type {
			case 5121:
				values[sidx[i]] = u32(svals[at])
			case 5123:
				values[sidx[i]] = u32(read_u16(svals, at))
			case 5125:
				values[sidx[i]] = read_u32(svals, at)
			}
		}
	}
	return values, .None
}

// Raw JOINTS_0 components (u8/u16 VEC4) as a flat count*4 slice.
@(private)
accessor_joints :: proc(
	doc: ^Doc,
	index: int,
) -> (
	values: []u32,
	count: int,
	err: assets.Asset_Error,
) {
	info := accessor_info(doc, index) or_return
	if info.components != 4 {
		return nil, 0, .MalformedGltf
	}
	switch info.component_type {
	case 5121, 5123:
	case:
		return nil, 0, .MalformedGltf
	}
	if info.normalized {
		return nil, 0, .MalformedGltf
	}

	packed := info.component_size * info.components
	values = make([]u32, info.count * info.components, doc.allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		if !accessor_in_bounds(buffer, info.offset, info.count, info.stride, packed) {
			delete(values, doc.allocator)
			return nil, 0, .MalformedGltf
		}
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + packed > len(buffer) {
				delete(values, doc.allocator)
				return nil, 0, .MalformedGltf
			}
			for component in 0 ..< info.components {
				at := base + component * info.component_size
				if info.component_type == 5121 {
					values[element * info.components + component] = u32(buffer[at])
				} else {
					values[element * info.components + component] = u32(read_u16(buffer, at))
				}
			}
		}
	}

	sidx, svals, serr := sparse_override_data(doc, index, packed)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, doc.allocator)
				return nil, 0, .MalformedGltf
			}

			dst := int(sidx[i]) * info.components
			mem.copy(
				raw_data(values[dst:][:info.components]),
				raw_data(svals[i * packed:][:packed]),
				packed,
			)
		}
	}
	return values, info.count, .None
}

// MAT4 instance matrices (inverseBindMatrices). accessor_info rejects
// MAT types, so the accessor/view fields are resolved directly here.
@(private)
accessor_mat4s :: proc(
	doc: ^Doc,
	index: int,
) -> (
	values: []vmath.Mat4,
	count: int,
	err: assets.Asset_Error,
) {
	accessors := array_field(doc.root, "accessors") or_return
	accessor := object_at(accessors, index) or_return
	component_type := int_field(accessor, "componentType", -1) or_return
	type_value, has_type := field(accessor, "type")
	type_name, type_ok := type_value.(json.String)
	if component_type != 5126 || !has_type || !type_ok || type_name != "MAT4" {
		return nil, 0, .MalformedGltf
	}

	count_value := int_field(accessor, "count", -1) or_return
	if count_value < 1 {
		return nil, 0, .MalformedGltf
	}

	view_index := int_field(accessor, "bufferView", -1) or_return
	if view_index < 0 {
		if _, has_sparse := field(accessor, "sparse"); !has_sparse {
			return nil, 0, .MalformedGltf
		}

		values = make([]vmath.Mat4, count_value, doc.allocator)
		for i in 0 ..< count_value {
			values[i] = vmath.identity()
		}

		sidx, svals, serr := sparse_override_data(doc, index, 64)
		if serr != .None {
			delete(values, doc.allocator)
			return nil, 0, serr
		}
		if sidx != nil {
			defer delete(sidx, doc_scratch_allocator(doc))
			for i in 0 ..< len(sidx) {
				if int(sidx[i]) >= count_value {
					delete(values, doc.allocator)
					return nil, 0, .MalformedGltf
				}
				mem.copy(raw_data(values[sidx[i]:][:1]), raw_data(svals[i * 64:][:64]), 64)
			}
		}
		return values, count_value, .None
	}

	views := array_field(doc.root, "bufferViews") or_return
	view := object_at(views, view_index) or_return
	buffer_index := int_field(view, "buffer", -1) or_return
	if buffer_index < 0 || buffer_index >= len(doc.buffers) {
		return nil, 0, .MalformedGltf
	}

	view_offset, _ := int_field(view, "byteOffset", 0)
	accessor_offset, _ := int_field(accessor, "byteOffset", 0)
	offset := view_offset + accessor_offset
	stride := 64
	if stride_value, has_stride := field(view, "byteStride"); has_stride {
		stride_ok_value, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride_ok_value <= 0 {
			return nil, 0, .MalformedGltf
		}
		stride = stride_ok_value
	}

	buffer := doc.buffers[buffer_index].data
	if offset < 0 {
		return nil, 0, .MalformedGltf
	}

	end := u64(offset) + u64(count_value - 1) * u64(stride) + 64
	if end > u64(len(buffer)) {
		return nil, 0, .MalformedGltf
	}

	values = make([]vmath.Mat4, count_value, doc.allocator)
	for element in 0 ..< count_value {
		base := offset + element * stride
		if base < 0 || base + 64 > len(buffer) {
			delete(values, doc.allocator)
			return nil, 0, .MalformedGltf
		}
		for column in 0 ..< 4 {
			for row in 0 ..< 4 {
				values[element][column][row] = read_f32(
					buffer,
					base + (column * 4 + row) * size_of(f32),
				)
			}
		}
	}

	sidx, svals, serr := sparse_override_data(doc, index, 64)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= count_value {
				delete(values, doc.allocator)
				return nil, 0, .MalformedGltf
			}
			mem.copy(raw_data(values[sidx[i]:][:1]), raw_data(svals[i * 64:][:64]), 64)
		}
	}
	return values, count_value, .None
}

@(private)
accessor_optional :: proc(
	state: ^Build_State,
	attributes: json.Object,
	name: string,
	components: int,
	raw_integers := false,
) -> (
	values: []f32,
	present: bool,
	err: assets.Asset_Error,
) {
	index, index_err := int_field(attributes, name, -1)
	if index_err != .None {
		return nil, false, index_err
	}
	if index < 0 {
		return nil, false, .None
	}

	vals, _, comps, acc_err := accessor_f32(state.doc, index, raw_integers)
	if acc_err != .None {
		return nil, false, acc_err
	}
	if comps != components {
		delete(vals, state.doc.allocator)
		return nil, false, .MalformedGltf
	}
	return vals, true, .None
}
