package assets

import "base:runtime"
import "core:encoding/base64"
import json "core:encoding/json"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import cm "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "src:memory"
import "src:pbr"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + Loaded_Pbr_Material types. Anything outside the subset is
// a typed Asset_Error, never a partial mesh.

@(private = "file")
Gltf_Buffer_Data :: struct {
	data:  []byte,
	owned: bool,
}

@(private = "file")
Gltf_Doc :: struct {
	root:           json.Object,
	buffers:        [dynamic]Gltf_Buffer_Data,
	base_directory: string,
	allocator:      runtime.Allocator,
	is_glb:         bool,
}

gltf_doc_destroy :: proc(doc: ^Gltf_Doc) {
	for index in 0 ..< len(doc.buffers) {
		if doc.buffers[index].owned {
			delete(doc.buffers[index].data, doc.allocator)
		}
	}
	delete(doc.buffers)
}

@(private = "file")
gltf_field :: proc(obj: json.Object, key: string) -> (json.Value, bool) {
	value, ok := obj[key]
	return value, ok
}

@(private = "file")
gltf_as_object :: proc(value: json.Value) -> (json.Object, bool) {
	#partial switch entry in value {
	case json.Object:
		return entry, true
	}
	return {}, false
}

@(private = "file")
gltf_as_array :: proc(value: json.Value) -> (json.Array, bool) {
	#partial switch entry in value {
	case json.Array:
		return entry, true
	}
	return {}, false
}

@(private = "file")
gltf_float :: proc(value: json.Value) -> (f64, bool) {
	#partial switch entry in value {
	case json.Integer:
		return f64(entry), true
	case json.Float:
		return entry, true
	}
	return 0, false
}

@(private = "file")
gltf_int :: proc(value: json.Value) -> (int, bool) {
	#partial switch entry in value {
	case json.Integer:
		return int(entry), true
	case json.Float:
		rounded := int(entry)
		if f64(rounded) == entry && entry >= -2147483648 && entry <= 4294967295 {
			return rounded, true
		}
	}
	return 0, false
}

@(private = "file")
gltf_int_field :: proc(obj: json.Object, key: string, fallback: int) -> (int, Asset_Error) {
	value, present := gltf_field(obj, key)
	if !present {
		return fallback, .None
	}

	parsed, ok := gltf_int(value)
	if !ok {
		return 0, .MalformedGltf
	}
	return parsed, .None
}

@(private = "file")
gltf_array_field :: proc(obj: json.Object, key: string) -> (json.Array, Asset_Error) {
	value, present := gltf_field(obj, key)
	if !present {
		return {}, .None
	}

	arr, ok := gltf_as_array(value)
	if !ok {
		return {}, .MalformedGltf
	}
	return arr, .None
}

@(private = "file")
gltf_object_at :: proc(arr: json.Array, index: int) -> (json.Object, Asset_Error) {
	if index < 0 || index >= len(arr) {
		return {}, .MalformedGltf
	}

	obj, ok := gltf_as_object(arr[index])
	if !ok {
		return {}, .MalformedGltf
	}
	return obj, .None
}

@(private = "file")
gltf_read_u16 :: proc(data: []byte, offset: int) -> u16 {
	return u16(data[offset]) | u16(data[offset + 1]) << 8
}

@(private = "file")
gltf_read_u32 :: proc(data: []byte, offset: int) -> u32 {
	return u32(gltf_read_u16(data, offset)) | u32(gltf_read_u16(data, offset + 2)) << 16
}

@(private = "file")
gltf_read_f32 :: proc(data: []byte, offset: int) -> f32 {
	return transmute(f32)gltf_read_u32(data, offset)
}

@(private = "file")
gltf_decode_data_uri :: proc(uri: string, allocator: runtime.Allocator) -> ([]byte, Asset_Error) {
	comma := strings.index_byte(uri, ',')
	if comma < 0 {
		return nil, .MalformedGltf
	}

	decoded, err := base64.decode(uri[comma + 1:], allocator = allocator)
	if err != nil {
		if _, is_alloc := err.(runtime.Allocator_Error); is_alloc {
			return nil, .AllocationFailed
		}
		return nil, .MalformedGltf
	}
	return decoded, .None
}

@(private = "file")
gltf_join_relative :: proc(doc: ^Gltf_Doc, relative: string) -> (path: string, err: Asset_Error) {
	if strings.contains(relative, "://") || strings.has_prefix(relative, "/") {
		return "", .UnsupportedGltf
	}

	joined, join_err := filepath.join({doc.base_directory, relative}, doc.allocator)
	if join_err != nil {
		return "", .AllocationFailed
	}
	return joined, .None
}

@(private = "file")
gltf_resolve_buffers :: proc(doc: ^Gltf_Doc, bin_data: []byte) -> Asset_Error {
	arr, arr_err := gltf_array_field(doc.root, "buffers")
	if arr_err != .None {
		return arr_err
	}

	doc.buffers = make([dynamic]Gltf_Buffer_Data, 0, len(arr), doc.allocator)
	for index in 0 ..< len(arr) {
		entry, obj_err := gltf_object_at(arr, index)
		if obj_err != .None {
			return obj_err
		}

		buffer_data: Gltf_Buffer_Data
		uri_value, has_uri := gltf_field(entry, "uri")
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
				decoded, dec_err := gltf_decode_data_uri(string(uri), doc.allocator)
				if dec_err != .None {
					return dec_err
				}
				buffer_data = {
					data  = decoded,
					owned = true,
				}
			} else {
				path, path_err := gltf_join_relative(doc, string(uri))
				if path_err != .None {
					return path_err
				}

				defer delete(path, doc.allocator)
				contents, read_err := os.read_entire_file(path, doc.allocator)
				if read_err != nil {
					return .FileNotFound
				}
				buffer_data = {
					data  = contents,
					owned = true,
				}
			}
		}

		byte_length, length_err := gltf_int_field(entry, "byteLength", -1)
		if length_err != .None {
			if buffer_data.owned {
				delete(buffer_data.data, doc.allocator)
			}
			return length_err
		}
		if byte_length > len(buffer_data.data) {
			if buffer_data.owned {
				delete(buffer_data.data, doc.allocator)
			}
			return .MalformedGltf
		}
		append(&doc.buffers, buffer_data)
	}
	return .None
}

@(private = "file")
Gltf_Accessor_Info :: struct {
	buffer_index:   int,
	offset:         int,
	stride:         int,
	component_type: int,
	component_size: int,
	components:     int,
	count:          int,
	normalized:     bool,
}

@(private = "file")
gltf_component_size :: proc(component_type: int) -> (int, bool) {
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
gltf_component_count :: proc(type_name: string) -> (int, Asset_Error) {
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
gltf_sparse_override_data :: proc(
	doc: ^Gltf_Doc,
	accessor_index: int,
	elem_size: int,
) -> (
	indices: []u32,
	values: []byte,
	err: Asset_Error,
) {
	accessors, acc_err := gltf_array_field(doc.root, "accessors")
	if acc_err != .None {
		return nil, nil, acc_err
	}

	accessor, obj_err := gltf_object_at(accessors, accessor_index)
	if obj_err != .None {
		return nil, nil, obj_err
	}

	sparse_value, has_sparse := gltf_field(accessor, "sparse")
	if !has_sparse {
		return nil, nil, .None
	}

	sparse, sparse_ok := gltf_as_object(sparse_value)
	if !sparse_ok {
		return nil, nil, .MalformedGltf
	}

	count, count_err := gltf_int_field(sparse, "count", -1)
	if count_err != .None {
		return nil, nil, count_err
	}
	if count < 0 {
		return nil, nil, .MalformedGltf
	}
	if count == 0 {
		return nil, nil, .None
	}

	indices_value, has_indices := gltf_field(sparse, "indices")
	values_value, has_values := gltf_field(sparse, "values")
	indices_obj, indices_ok := gltf_as_object(indices_value)
	values_obj, values_ok := gltf_as_object(values_value)
	if !has_indices || !has_values || !indices_ok || !values_ok {
		return nil, nil, .MalformedGltf
	}

	idx_type, idx_type_err := gltf_int_field(indices_obj, "componentType", -1)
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

	views, views_err := gltf_array_field(doc.root, "bufferViews")
	if views_err != .None {
		return nil, nil, views_err
	}

	resolve_view :: proc(
		doc: ^Gltf_Doc,
		views: json.Array,
		obj: json.Object,
	) -> (
		data: []byte,
		offset: int,
		err: Asset_Error,
	) {
		view_index, view_err := gltf_int_field(obj, "bufferView", -1)
		if view_err != .None {
			return nil, 0, view_err
		}
		if view_index < 0 {
			return nil, 0, .MalformedGltf
		}

		view, view_obj_err := gltf_object_at(views, view_index)
		if view_obj_err != .None {
			return nil, 0, view_obj_err
		}

		buffer_index, buffer_err := gltf_int_field(view, "buffer", -1)
		if buffer_err != .None {
			return nil, 0, buffer_err
		}
		if buffer_index < 0 || buffer_index >= len(doc.buffers) {
			return nil, 0, .MalformedGltf
		}

		view_offset, _ := gltf_int_field(view, "byteOffset", 0)
		byte_offset, _ := gltf_int_field(obj, "byteOffset", 0)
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

	indices = make([]u32, count, doc.allocator)
	for i in 0 ..< count {
		at := idx_off + i * idx_size
		switch idx_type {
		case 5121:
			indices[i] = u32(idx_data[at])
		case 5123:
			indices[i] = u32(gltf_read_u16(idx_data, at))
		case 5125:
			indices[i] = gltf_read_u32(idx_data, at)
		}
	}
	return indices, val_data[val_off:val_off + count * elem_size], .None
}

@(private = "file")
gltf_accessor_info :: proc(doc: ^Gltf_Doc, index: int) -> (Gltf_Accessor_Info, Asset_Error) {
	arr, arr_err := gltf_array_field(doc.root, "accessors")
	if arr_err != .None {
		return {}, arr_err
	}

	accessor, obj_err := gltf_object_at(arr, index)
	if obj_err != .None {
		return {}, obj_err
	}

	info: Gltf_Accessor_Info
	component_type, ct_err := gltf_int_field(accessor, "componentType", -1)
	if ct_err != .None {
		return {}, ct_err
	}

	component_size, size_ok := gltf_component_size(component_type)
	if !size_ok {
		return {}, .MalformedGltf
	}

	info.component_type = component_type
	info.component_size = component_size
	type_value, has_type := gltf_field(accessor, "type")
	if !has_type {
		return {}, .MalformedGltf
	}

	type_name, is_string := type_value.(json.String)
	if !is_string {
		return {}, .MalformedGltf
	}

	components, comp_err := gltf_component_count(string(type_name))
	if comp_err != .None {
		return {}, comp_err
	}

	info.components = components
	count, count_err := gltf_int_field(accessor, "count", -1)
	if count_err != .None {
		return {}, count_err
	}
	if count < 1 {
		return {}, .MalformedGltf
	}

	info.count = count
	view_index, view_err := gltf_int_field(accessor, "bufferView", -1)
	if view_err != .None {
		return {}, view_err
	}
	if view_index < 0 {
		if _, has_sparse := gltf_field(accessor, "sparse"); !has_sparse {
			return {}, .MalformedGltf
		}

		info.buffer_index = -1
		info.offset = 0
		info.stride = component_size * components
		if normalized_value, present := gltf_field(accessor, "normalized"); present {
			normalized, is_bool := normalized_value.(json.Boolean)
			if !is_bool {
				return {}, .MalformedGltf
			}
			info.normalized = bool(normalized)
		}
		return info, .None
	}

	views, views_err := gltf_array_field(doc.root, "bufferViews")
	if views_err != .None {
		return {}, views_err
	}

	view, view_obj_err := gltf_object_at(views, view_index)
	if view_obj_err != .None {
		return {}, view_obj_err
	}

	buffer_index, buffer_err := gltf_int_field(view, "buffer", -1)
	if buffer_err != .None {
		return {}, buffer_err
	}
	if buffer_index < 0 || buffer_index >= len(doc.buffers) {
		return {}, .MalformedGltf
	}

	info.buffer_index = buffer_index
	view_offset, _ := gltf_int_field(view, "byteOffset", 0)
	accessor_offset, _ := gltf_int_field(accessor, "byteOffset", 0)
	info.offset = view_offset + accessor_offset
	stride_value, has_stride := gltf_field(view, "byteStride")
	if has_stride {
		stride, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride <= 0 {
			return {}, .MalformedGltf
		}
		info.stride = stride
	} else {
		info.stride = component_size * components
	}
	if normalized_value, present := gltf_field(accessor, "normalized"); present {
		normalized, is_bool := normalized_value.(json.Boolean)
		if !is_bool {
			return {}, .MalformedGltf
		}
		info.normalized = bool(normalized)
	}
	return info, .None
}

@(private = "file")
gltf_read_component_f32 :: proc(data: []byte, offset: int, info: Gltf_Accessor_Info) -> f32 {
	switch info.component_type {
	case 5126:
		return gltf_read_f32(data, offset)
	case 5121:
		if !info.normalized {
			return f32(data[offset])
		}
		return f32(data[offset]) / 255
	case 5123:
		if !info.normalized {
			return f32(gltf_read_u16(data, offset))
		}
		return f32(gltf_read_u16(data, offset)) / 65535
	case 5125:
		return f32(gltf_read_u32(data, offset)) / 4294967295
	case 5120:
		value := i8(data[offset])
		if !info.normalized {
			return f32(value)
		}
		return max(f32(value) / 127, -1)
	case 5122:
		value := i16(gltf_read_u16(data, offset))
		if !info.normalized {
			return f32(value)
		}
		return max(f32(value) / 32767, -1)
	case 5124:
		value := cast(i32)gltf_read_u32(data, offset)
		return max(f32(value) / 2147483647, -1)
	}
	return 0
}

@(private = "file")
gltf_accessor_f32 :: proc(
	doc: ^Gltf_Doc,
	index: int,
	raw_integers := false,
) -> (
	values: []f32,
	count: int,
	components: int,
	err: Asset_Error,
) {
	info, info_err := gltf_accessor_info(doc, index)
	if info_err != .None {
		return nil, 0, 0, info_err
	}

	raw_ok := raw_integers && info.component_type >= 5120 && info.component_type <= 5123
	if info.component_type != 5126 && !info.normalized && !raw_ok {
		return nil, 0, 0, .UnsupportedGltf
	}

	packed := info.component_size * info.components
	values = make([]f32, info.count * info.components, doc.allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		if info.offset < 0 {
			delete(values, doc.allocator)
			return nil, 0, 0, .MalformedGltf
		}

		end := u64(info.offset) + u64(info.count - 1) * u64(info.stride) + u64(packed)
		if end > u64(len(buffer)) {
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
				values[element * info.components + component] = gltf_read_component_f32(
					buffer,
					base + component * info.component_size,
					info,
				)
			}
		}
	}

	sidx, svals, serr := gltf_sparse_override_data(doc, index, packed)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc.allocator)
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, doc.allocator)
				return nil, 0, 0, .MalformedGltf
			}

			dst := int(sidx[i]) * info.components
			for component in 0 ..< info.components {
				values[dst + component] = gltf_read_component_f32(
					svals[i * packed:],
					component * info.component_size,
					info,
				)
			}
		}
	}
	return values, info.count, info.components, .None
}

@(private = "file")
gltf_accessor_indices :: proc(doc: ^Gltf_Doc, index: int) -> (values: []u32, err: Asset_Error) {
	info, info_err := gltf_accessor_info(doc, index)
	if info_err != .None {
		return nil, info_err
	}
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
		if info.offset < 0 {
			delete(values, doc.allocator)
			return nil, .MalformedGltf
		}

		end := u64(info.offset) + u64(info.count - 1) * u64(info.stride) + u64(info.component_size)
		if end > u64(len(buffer)) {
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
				values[element] = u32(gltf_read_u16(buffer, base))
			case 5125:
				values[element] = gltf_read_u32(buffer, base)
			}
		}
	}

	sidx, svals, serr := gltf_sparse_override_data(doc, index, info.component_size)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, serr
	}
	if sidx != nil {
		defer delete(sidx, doc.allocator)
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
				values[sidx[i]] = u32(gltf_read_u16(svals, at))
			case 5125:
				values[sidx[i]] = gltf_read_u32(svals, at)
			}
		}
	}
	return values, .None
}

// Raw JOINTS_0 components (u8/u16 VEC4) as a flat count*4 slice.
@(private = "file")
gltf_accessor_joints :: proc(
	doc: ^Gltf_Doc,
	index: int,
) -> (
	values: []u32,
	count: int,
	err: Asset_Error,
) {
	info, info_err := gltf_accessor_info(doc, index)
	if info_err != .None {
		return nil, 0, info_err
	}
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
		if info.offset < 0 {
			delete(values, doc.allocator)
			return nil, 0, .MalformedGltf
		}

		end := u64(info.offset) + u64(info.count - 1) * u64(info.stride) + u64(packed)
		if end > u64(len(buffer)) {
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
					values[element * info.components + component] = u32(gltf_read_u16(buffer, at))
				}
			}
		}
	}

	sidx, svals, serr := gltf_sparse_override_data(doc, index, packed)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc.allocator)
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

// MAT4 instance matrices (inverseBindMatrices). gltf_accessor_info rejects
// MAT types, so the accessor/view fields are resolved directly here.
@(private = "file")
gltf_accessor_mat4s :: proc(
	doc: ^Gltf_Doc,
	index: int,
) -> (
	values: []vmath.Mat4f,
	count: int,
	err: Asset_Error,
) {
	accessors, acc_err := gltf_array_field(doc.root, "accessors")
	if acc_err != .None {
		return nil, 0, acc_err
	}

	accessor, obj_err := gltf_object_at(accessors, index)
	if obj_err != .None {
		return nil, 0, obj_err
	}

	component_type, ct_err := gltf_int_field(accessor, "componentType", -1)
	if ct_err != .None {
		return nil, 0, ct_err
	}

	type_value, has_type := gltf_field(accessor, "type")
	type_name, type_ok := type_value.(json.String)
	if component_type != 5126 || !has_type || !type_ok || type_name != "MAT4" {
		return nil, 0, .MalformedGltf
	}

	count_value, count_err := gltf_int_field(accessor, "count", -1)
	if count_err != .None {
		return nil, 0, count_err
	}
	if count_value < 1 {
		return nil, 0, .MalformedGltf
	}

	view_index, view_err := gltf_int_field(accessor, "bufferView", -1)
	if view_err != .None {
		return nil, 0, view_err
	}
	if view_index < 0 {
		if _, has_sparse := gltf_field(accessor, "sparse"); !has_sparse {
			return nil, 0, .MalformedGltf
		}
		values = make([]vmath.Mat4f, count_value, doc.allocator)
		for i in 0 ..< count_value {
			values[i] = vmath.identity4f()
		}

		sidx, svals, serr := gltf_sparse_override_data(doc, index, 64)
		if serr != .None {
			delete(values, doc.allocator)
			return nil, 0, serr
		}
		if sidx != nil {
			defer delete(sidx, doc.allocator)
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

	views, views_err := gltf_array_field(doc.root, "bufferViews")
	if views_err != .None {
		return nil, 0, views_err
	}

	view, view_obj_err := gltf_object_at(views, view_index)
	if view_obj_err != .None {
		return nil, 0, view_obj_err
	}

	buffer_index, buffer_err := gltf_int_field(view, "buffer", -1)
	if buffer_err != .None {
		return nil, 0, buffer_err
	}
	if buffer_index < 0 || buffer_index >= len(doc.buffers) {
		return nil, 0, .MalformedGltf
	}

	view_offset, _ := gltf_int_field(view, "byteOffset", 0)
	accessor_offset, _ := gltf_int_field(accessor, "byteOffset", 0)
	offset := view_offset + accessor_offset
	stride := 64
	if stride_value, has_stride := gltf_field(view, "byteStride"); has_stride {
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

	values = make([]vmath.Mat4f, count_value, doc.allocator)
	for element in 0 ..< count_value {
		base := offset + element * stride
		if base < 0 || base + 64 > len(buffer) {
			delete(values, doc.allocator)
			return nil, 0, .MalformedGltf
		}
		for column in 0 ..< 4 {
			for row in 0 ..< 4 {
				values[element][column][row] = gltf_read_f32(
					buffer,
					base + (column * 4 + row) * size_of(f32),
				)
			}
		}
	}

	sidx, svals, serr := gltf_sparse_override_data(doc, index, 64)
	if serr != .None {
		delete(values, doc.allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc.allocator)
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

@(private = "file")
gltf_rigs_cleanup :: proc(
	state: ^Gltf_Build_State,
	parents: []int,
	rest_t: []vmath.Vec3f,
	rest_r: []vmath.Vec4f,
	rest_s: []vmath.Vec3f,
	rest_local: []vmath.Mat4f,
	anims: []Gltf_Animation,
) {
	delete(parents)
	delete(rest_t)
	delete(rest_r)
	delete(rest_s)
	delete(rest_local)
	for anim in anims {
		for sampler in anim.samplers {
			delete(sampler.times)
			delete(sampler.output)
		}

		delete(anim.samplers)
		delete(anim.channels)
	}

	delete(anims)
	for rig in state.rigs {
		gltf_skin_rig_destroy(rig)
	}

	delete(state.rigs)
	state.rigs = nil
}

// Builds one Skin_Rig per skin plus the shared hierarchy/rest/animation
// arrays (owned by rig 0). Only called when the document has skins.
@(private = "file")
gltf_build_rigs :: proc(
	state: ^Gltf_Build_State,
	nodes: json.Array,
	skins: json.Array,
	allocator: runtime.Allocator,
) -> Asset_Error {
	doc := state.doc
	node_count := len(nodes)
	parents := make([]int, node_count, allocator)
	rest_t := make([]vmath.Vec3f, node_count, allocator)
	rest_r := make([]vmath.Vec4f, node_count, allocator)
	rest_s := make([]vmath.Vec3f, node_count, allocator)
	rest_local := make([]vmath.Mat4f, node_count, allocator)

	anims: []Gltf_Animation
	for i in 0 ..< node_count {
		parents[i] = -1
	}
	for i in 0 ..< node_count {
		node, node_err := gltf_object_at(nodes, i)
		if node_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return node_err
		}

		translation, t_err := gltf_number_array(node, "translation", 3, {0, 0, 0})
		if t_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return t_err
		}

		rotation, r_err := gltf_number_array(node, "rotation", 4, {0, 0, 0, 1})
		if r_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return r_err
		}

		scale, s_err := gltf_number_array(node, "scale", 3, {1, 1, 1})
		if s_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return s_err
		}

		rest_t[i] = {f32(translation[0]), f32(translation[1]), f32(translation[2])}
		rest_r[i] = {f32(rotation[0]), f32(rotation[1]), f32(rotation[2]), f32(rotation[3])}
		rest_s[i] = {f32(scale[0]), f32(scale[1]), f32(scale[2])}
		local_matrix, local_err := gltf_node_matrix(node)
		if local_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return local_err
		}

		rest_local[i] = local_matrix
		if children_value, present := gltf_field(node, "children"); present {
			children, children_ok := gltf_as_array(children_value)
			if !children_ok {
				gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}
			for child_value in children {
				child, child_ok := gltf_int(child_value)
				if !child_ok || child < 0 || child >= node_count {
					gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
					return .MalformedGltf
				}
				parents[child] = i
			}
		}
	}

	has_anim := false
	if anims_value, has_anims := gltf_field(doc.root, "animations"); has_anims {
		anim_values, anims_ok := gltf_as_array(anims_value)
		if !anims_ok {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return .MalformedGltf
		}
		if len(anim_values) > 0 {
			anims = make([]Gltf_Animation, len(anim_values), allocator)
			for ai in 0 ..< len(anim_values) {
				anim := &anims[ai]
				anim_obj, anim_obj_err := gltf_object_at(anim_values, ai)
				if anim_obj_err != .None {
					gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
					return anim_obj_err
				}

				samplers_value, has_samplers := gltf_field(anim_obj, "samplers")
				channels_value, has_channels := gltf_field(anim_obj, "channels")
				if has_samplers || has_channels {
					sampler_values, samplers_ok := gltf_as_array(samplers_value)
					channel_values, channels_ok := gltf_as_array(channels_value)
					if !samplers_ok || !channels_ok {
						gltf_rigs_cleanup(
							state,
							parents,
							rest_t,
							rest_r,
							rest_s,
							rest_local,
							anims,
						)
						return .MalformedGltf
					}

					anim.samplers = make([]Gltf_Sampler, len(sampler_values), allocator)
					for si in 0 ..< len(sampler_values) {
						sampler_obj, sampler_ok := gltf_as_object(sampler_values[si])
						if !sampler_ok {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}

						input_index, input_err := gltf_int_field(sampler_obj, "input", -1)
						output_index, output_err := gltf_int_field(sampler_obj, "output", -1)
						if input_err != .None ||
						   output_err != .None ||
						   input_index < 0 ||
						   output_index < 0 {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}

						interp_value, has_interp := gltf_field(sampler_obj, "interpolation")
						interp_name, interp_ok := interp_value.(json.String)
						interpolation: Gltf_Anim_Interpolation
						if !has_interp || (interp_ok && interp_name == "LINEAR") {
							interpolation = .Linear
						} else if interp_ok && interp_name == "STEP" {
							interpolation = .Step
						} else if interp_ok && interp_name == "CUBICSPLINE" {
							interpolation = .CubicSpline
						} else {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}

						times, time_count, time_comps, times_err := gltf_accessor_f32(
							doc,
							input_index,
						)
						if times_err != .None || time_comps != 1 {
							if times != nil {
								delete(times, doc.allocator)
							}

							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf if times_err == .None else times_err
						}

						output, output_count, out_comps, out_read_err := gltf_accessor_f32(
							doc,
							output_index,
						)
						if out_read_err != .None {
							delete(times, doc.allocator)
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return out_read_err
						}
						if interpolation == .CubicSpline && output_count != time_count * 3 {
							delete(times, doc.allocator)
							delete(output, doc.allocator)
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}
						anim.samplers[si] = {
							times         = times,
							output        = output,
							components    = out_comps,
							interpolation = interpolation,
						}
						if len(times) > 0 {
							anim.duration = max(anim.duration, times[len(times) - 1])
						}
					}

					anim.channels = make([]Gltf_Channel, len(channel_values), allocator)
					written_channels := 0
					for ci in 0 ..< len(channel_values) {
						channel_obj, channel_ok := gltf_as_object(channel_values[ci])
						if !channel_ok {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}

						target_value, has_target := gltf_field(channel_obj, "target")
						target, target_ok := gltf_as_object(target_value)
						sampler_index, sampler_err := gltf_int_field(channel_obj, "sampler", -1)
						node_index, node_err := gltf_int_field(target, "node", -1)
						path_value, has_path := gltf_field(target, "path")
						path_name, path_ok := path_value.(json.String)
						if !has_target ||
						   !target_ok ||
						   sampler_err != .None ||
						   node_err != .None ||
						   sampler_index < 0 ||
						   sampler_index >= len(anim.samplers) ||
						   node_index < 0 ||
						   node_index >= node_count ||
						   !has_path ||
						   !path_ok {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}

						path: Gltf_Anim_Path
						expected_comps := 3
						switch path_name {
						case "translation":
							path = .Translation
						case "rotation":
							path = .Rotation
							expected_comps = 4
						case "scale":
							path = .Scale
						case "weights":
							path = .Weights
						case:
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}
						if path != .Weights &&
						   anim.samplers[sampler_index].components != expected_comps {
							gltf_rigs_cleanup(
								state,
								parents,
								rest_t,
								rest_r,
								rest_s,
								rest_local,
								anims,
							)
							return .MalformedGltf
						}
						anim.channels[written_channels] = {
							sampler = sampler_index,
							node    = node_index,
							path    = path,
						}
						written_channels += 1
					}

					anim.channels = anim.channels[:written_channels]
					if len(anim.channels) > 0 {
						has_anim = true
					}
				}
			}
		}
	}

	max_weight_comps := 1
	for a in anims {
		for channel in a.channels {
			if channel.path == .Weights {
				max_weight_comps = max(max_weight_comps, a.samplers[channel.sampler].components)
			}
		}
	}

	state.rigs = make([]^Skin_Rig, len(skins), allocator)
	for skin_index in 0 ..< len(skins) {
		skin, skin_obj_err := gltf_object_at(skins, skin_index)
		if skin_obj_err != .None {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return skin_obj_err
		}

		joints_field, has_joints_field := gltf_field(skin, "joints")
		joint_values, joints_ok := gltf_as_array(joints_field)
		if !has_joints_field || !joints_ok || len(joint_values) == 0 {
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return .MalformedGltf
		}

		joint_nodes := make([]int, len(joint_values), allocator)
		for j in 0 ..< len(joint_values) {
			jn, jn_ok := gltf_int(joint_values[j])
			if !jn_ok || jn < 0 || jn >= node_count {
				delete(joint_nodes, allocator)
				gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}
			joint_nodes[j] = jn
		}

		ibms := make([]vmath.Mat4f, len(joint_nodes), allocator)
		for j in 0 ..< len(ibms) {
			ibms[j] = vmath.identity4f()
		}

		ibm_index, ibm_err := gltf_int_field(skin, "inverseBindMatrices", -1)
		if ibm_err != .None {
			delete(joint_nodes, allocator)
			delete(ibms, allocator)
			gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
			return ibm_err
		}
		if ibm_index >= 0 {
			ibm_values, ibm_count, ibm_read_err := gltf_accessor_mat4s(doc, ibm_index)
			if ibm_read_err != .None {
				delete(joint_nodes, allocator)
				delete(ibms, allocator)
				gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return ibm_read_err
			}
			if ibm_count != len(joint_nodes) {
				delete(joint_nodes, allocator)
				delete(ibms, allocator)
				delete(ibm_values, doc.allocator)
				gltf_rigs_cleanup(state, parents, rest_t, rest_r, rest_s, rest_local, anims)
				return .MalformedGltf
			}

			delete(ibms, allocator)
			ibms = ibm_values
		}

		rig := new(Skin_Rig, allocator)
		rig.joint_nodes = joint_nodes
		rig.ibms = ibms
		rig.scratch_t = make([]vmath.Vec3f, node_count, allocator)
		rig.scratch_r = make([]vmath.Vec4f, node_count, allocator)
		rig.scratch_s = make([]vmath.Vec3f, node_count, allocator)
		rig.scratch_locals = make([]vmath.Mat4f, node_count, allocator)
		rig.scratch_mats = make([]vmath.Mat4f, len(joint_nodes), allocator)
		rig.scratch_path = make([]int, node_count, allocator)
		rig.scratch_weights = make([]f32, max_weight_comps, allocator)
		state.rigs[skin_index] = rig
	}
	if len(state.rigs) == 0 {
		rig := new(Skin_Rig, allocator)
		rig.joint_nodes = make([]int, 0, allocator)
		rig.ibms = make([]vmath.Mat4f, 0, allocator)
		rig.scratch_t = make([]vmath.Vec3f, node_count, allocator)
		rig.scratch_r = make([]vmath.Vec4f, node_count, allocator)
		rig.scratch_s = make([]vmath.Vec3f, node_count, allocator)
		rig.scratch_locals = make([]vmath.Mat4f, node_count, allocator)
		rig.scratch_mats = make([]vmath.Mat4f, 0, allocator)
		rig.scratch_path = make([]int, node_count, allocator)
		rig.scratch_weights = make([]f32, max_weight_comps, allocator)
		state.rigs = make([]^Skin_Rig, 1, allocator)
		state.rigs[0] = rig
	}
	if len(state.rigs) > 0 {
		owner := state.rigs[0]
		owner.parents = parents
		owner.rest_t = rest_t
		owner.rest_r = rest_r
		owner.rest_s = rest_s
		owner.rest_local = rest_local
		owner.anims = anims
		owner.has_anim = has_anim
		owner.owns_shared = true
		for rig in state.rigs[1:] {
			rig.parents = parents
			rig.rest_t = rest_t
			rig.rest_r = rest_r
			rig.rest_s = rest_s
			rig.rest_local = rest_local
			rig.anims = anims
			rig.has_anim = has_anim
		}
	}
	return .None
}

@(private = "file")
gltf_weights_field :: proc(obj: json.Object) -> (values: []f32, present: bool, err: Asset_Error) {
	value, has := gltf_field(obj, "weights")
	if !has {
		return nil, false, .None
	}

	arr, ok := gltf_as_array(value)
	if !ok {
		return nil, true, .MalformedGltf
	}

	values = make([]f32, len(arr), context.temp_allocator)
	for i in 0 ..< len(arr) {
		number, num_ok := gltf_float(arr[i])
		if !num_ok {
			return nil, true, .MalformedGltf
		}
		values[i] = f32(number)
	}
	return values, true, .None
}

@(private = "file")
gltf_number_array :: proc(
	obj: json.Object,
	key: string,
	expected: int,
	fallback: []f64,
) -> (
	values: []f64,
	err: Asset_Error,
) {
	// Values are returned in a temp-allocator slice owned by the caller frame;
	// all callers are within one parse_gltf_bytes call.
	value, present := gltf_field(obj, key)
	if !present {
		return fallback, .None
	}

	arr, ok := gltf_as_array(value)
	if !ok || len(arr) != expected {
		return nil, .MalformedGltf
	}

	values = make([]f64, expected, context.temp_allocator)
	for index in 0 ..< expected {
		number, num_ok := gltf_float(arr[index])
		if !num_ok {
			return nil, .MalformedGltf
		}
		values[index] = number
	}
	return values, .None
}

@(private = "file")
gltf_quat_matrix :: proc(x, y, z, w: f32) -> vmath.Mat4f {
	length_squared := x * x + y * y + z * z + w * w
	if length_squared == 0 {
		return vmath.identity4f()
	}

	inv := 1 / cm.sqrt(length_squared)
	nx, ny, nz, nw := x * inv, y * inv, z * inv, w * inv
	xx, yy, zz := nx * nx, ny * ny, nz * nz
	xy, xz, yz := nx * ny, nx * nz, ny * nz
	xw, yw, zw := nx * nw, ny * nw, nz * nw
	// Column-major: m[col] holds the image of basis vector col.
	return vmath.Mat4f {
		{1 - 2 * (yy + zz), 2 * (xy + zw), 2 * (xz - yw), 0},
		{2 * (xy - zw), 1 - 2 * (xx + zz), 2 * (yz + xw), 0},
		{2 * (xz + yw), 2 * (yz - xw), 1 - 2 * (xx + yy), 0},
		{0, 0, 0, 1},
	}
}

@(private = "file")
gltf_node_matrix :: proc(node: json.Object) -> (vmath.Mat4f, Asset_Error) {
	if matrix_value, present := gltf_field(node, "matrix"); present {
		arr, ok := gltf_as_array(matrix_value)
		if !ok || len(arr) != 16 {
			return {}, .MalformedGltf
		}

		result: vmath.Mat4f
		for column in 0 ..< 4 {
			for row in 0 ..< 4 {
				number, num_ok := gltf_float(arr[column * 4 + row])
				if !num_ok {
					return {}, .MalformedGltf
				}
				result[column][row] = f32(number)
			}
		}
		return result, .None
	}

	translation, t_err := gltf_number_array(node, "translation", 3, {0, 0, 0})
	if t_err != .None {
		return {}, t_err
	}

	rotation, r_err := gltf_number_array(node, "rotation", 4, {0, 0, 0, 1})
	if r_err != .None {
		return {}, r_err
	}

	scale, s_err := gltf_number_array(node, "scale", 3, {1, 1, 1})
	if s_err != .None {
		return {}, s_err
	}
	return gltf_trs_matrix(
			{f32(translation[0]), f32(translation[1]), f32(translation[2])},
			{f32(rotation[0]), f32(rotation[1]), f32(rotation[2]), f32(rotation[3])},
			{f32(scale[0]), f32(scale[1]), f32(scale[2])},
		),
		.None
}

gltf_trs_matrix :: proc(t: vmath.Vec3f, q: vmath.Vec4f, s: vmath.Vec3f) -> vmath.Mat4f {
	scale_mat := vmath.Mat4f{{s.x, 0, 0, 0}, {0, s.y, 0, 0}, {0, 0, s.z, 0}, {0, 0, 0, 1}}
	return vmath.mul_mat_mat(
		vmath.translation4f(t),
		vmath.mul_mat_mat(gltf_quat_matrix(q.x, q.y, q.z, q.w), scale_mat),
	)
}

// Inverse-transpose of the upper 3x3, returned as rows, plus determinant.
@(private = "file")
gltf_normal_matrix :: proc(world: vmath.Mat4f) -> (rows: [3]vmath.Vec3f, determinant: f32) {
	a00 := vmath.at(world, 0, 0)
	a01 := vmath.at(world, 0, 1)
	a02 := vmath.at(world, 0, 2)
	a10 := vmath.at(world, 1, 0)
	a11 := vmath.at(world, 1, 1)
	a12 := vmath.at(world, 1, 2)
	a20 := vmath.at(world, 2, 0)
	a21 := vmath.at(world, 2, 1)
	a22 := vmath.at(world, 2, 2)
	// Cofactor matrix scaled by 1/determinant is the inverse-transpose.
	c00 := a11 * a22 - a12 * a21
	c01 := -(a10 * a22 - a12 * a20)
	c02 := a10 * a21 - a11 * a20
	c10 := -(a01 * a22 - a02 * a21)
	c11 := a00 * a22 - a02 * a20
	c12 := -(a00 * a21 - a01 * a20)
	c20 := a01 * a12 - a02 * a11
	c21 := -(a00 * a12 - a02 * a10)
	c22 := a00 * a11 - a01 * a10
	determinant = a00 * c00 + a01 * c01 + a02 * c02
	if determinant != 0 {
		inv := 1 / determinant
		c00 *= inv; c01 *= inv; c02 *= inv
		c10 *= inv; c11 *= inv; c12 *= inv
		c20 *= inv; c21 *= inv; c22 *= inv
	}

	rows = {{c00, c01, c02}, {c10, c11, c12}, {c20, c21, c22}}
	return rows, determinant
}

Gltf_Submesh :: struct {
	mesh:                 Mesh,
	material:             Loaded_Pbr_Material,
	variant_materials:    [dynamic]Loaded_Pbr_Material,
	variant_present:      []bool,
	bind_positions:       [dynamic]vmath.Vec3f,
	bind_normals:         [dynamic]vmath.Vec3f,
	bind_tangents:        [dynamic]vmath.Vec4f,
	bind_joints:          [dynamic]u32,
	bind_weights:         [dynamic]f32,
	skin_rig:             ^Skin_Rig,
	rig_owned:            bool,
	bind_normals_valid:   bool,
	bind_tangents_valid:  bool,
	morph_positions:      [dynamic]vmath.Vec3f,
	morph_normals:        [dynamic]vmath.Vec3f,
	morph_tangents:       [dynamic]vmath.Vec3f,
	bind_uvs:             [dynamic]vmath.Vec2f,
	bind_uv1s:            [dynamic]vmath.Vec2f,
	bind_colors:          [dynamic]vmath.Vec4f,
	morph_uvs:            [dynamic]vmath.Vec2f,
	morph_uv1s:           [dynamic]vmath.Vec2f,
	morph_colors:         [dynamic]vmath.Vec4f,
	morph_count:          int,
	morph_node:           int,
	morph_weights_static: []f32,
	morph_normals_valid:  bool,
	morph_tangents_valid: bool,
	morph_uvs_valid:      bool,
	morph_uv1s_valid:     bool,
	morph_colors_valid:   bool,
}

Gltf_Authored_Camera :: struct {
	position: vmath.Vec3f,
	forward:  vmath.Vec3f,
	fov_y:    f32,
	near:     f32,
	far:      f32,
}

Gltf_Light_Kind :: enum u8 {
	Directional,
	Point,
	Spot,
}

Gltf_Light :: struct {
	kind:       Gltf_Light_Kind,
	color:      vmath.Vec3f,
	intensity:  f32,
	range:      f32,
	position:   vmath.Vec3f,
	direction:  vmath.Vec3f,
	inner_cone: f32,
	outer_cone: f32,
}

@(private = "file")
Gltf_Prim_Record :: struct {
	vert_start, vert_count:   int,
	index_start, index_count: int,
	material_index:           int,
	skin_index:               int,
	skinned:                  bool,
	has_normals:              bool,
	has_tangents:             bool,
	node_index:               int,
	morph_count:              int,
	morph_start:              int,
	morph_weights:            []f32,
	morph_normals_complete:   bool,
	morph_tangents_complete:  bool,
	morph_uvs_complete:       bool,
	morph_uv1s_complete:      bool,
	morph_colors_complete:    bool,
	variant_materials:        []int,
}

Gltf_Build_State :: struct {
	doc:                 ^Gltf_Doc,
	mesh:                Mesh,
	records:             [dynamic]Gltf_Prim_Record,
	needs_normals:       [dynamic][2]int,
	path:                [dynamic]int,
	node_worlds:         [dynamic]vmath.Mat4f,
	skip_meshes:         bool,
	bind_positions:      [dynamic]vmath.Vec3f,
	bind_normals:        [dynamic]vmath.Vec3f,
	bind_tangents:       [dynamic]vmath.Vec4f,
	bind_joints:         [dynamic]u32,
	bind_weights:        [dynamic]f32,
	morph_pos_deltas:    [dynamic]vmath.Vec3f,
	morph_norm_deltas:   [dynamic]vmath.Vec3f,
	morph_tan_deltas:    [dynamic]vmath.Vec3f,
	bind_uvs:            [dynamic]vmath.Vec2f,
	bind_uv1s:           [dynamic]vmath.Vec2f,
	bind_colors:         [dynamic]vmath.Vec4f,
	morph_uv_deltas:     [dynamic]vmath.Vec2f,
	morph_uv1_deltas:    [dynamic]vmath.Vec2f,
	morph_color_deltas:  [dynamic]vmath.Vec4f,
	rigs:                []^Skin_Rig,
	any_tangent_missing: bool,
}

@(private = "file")
gltf_build_destroy :: proc(state: ^Gltf_Build_State) {
	mesh_destroy(&state.mesh)
	delete(state.needs_normals)
	delete(state.path)
	delete(state.node_worlds)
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
	for rig in state.rigs {
		gltf_skin_rig_destroy(rig)
	}

	delete(state.rigs)
	delete(state.records)
}

@(private = "file")
gltf_read_morph_delta_vals :: proc(
	state: ^Gltf_Build_State,
	target: json.Object,
	key: string,
	vertex_count: int,
	expected_components: int,
) -> (
	vals: []f32,
	present: bool,
	err: Asset_Error,
) {
	index, idx_err := gltf_int_field(target, key, -1)
	if idx_err != .None {
		return nil, false, idx_err
	}
	if index < 0 {
		return nil, false, .None
	}

	v, count, comps, read_err := gltf_accessor_f32(state.doc, index, true)
	if read_err != .None {
		return nil, false, read_err
	}
	if comps != expected_components || count != vertex_count {
		delete(v, state.doc.allocator)
		return nil, false, .MalformedGltf
	}
	return v, true, .None
}

gltf_append_primitive :: proc(
	state: ^Gltf_Build_State,
	primitive: json.Object,
	world: vmath.Mat4f,
	skin_index: int,
	node_index: int,
	morph_weights: []f32,
) -> Asset_Error {
	doc := state.doc
	prim_mode := 4
	if mode_value, present := gltf_field(primitive, "mode"); present {
		mode, mode_ok := gltf_int(mode_value)
		if !mode_ok {
			return .MalformedGltf
		}
		if mode != 4 && mode != 5 && mode != 6 {
			return .UnsupportedGltf
		}
		prim_mode = mode
	}

	attributes_value, has_attributes := gltf_field(primitive, "attributes")
	if !has_attributes {
		return .MalformedGltf
	}

	attributes, attrs_ok := gltf_as_object(attributes_value)
	if !attrs_ok {
		return .MalformedGltf
	}

	pos_index, pos_ok := gltf_int_field(attributes, "POSITION", -1)
	if pos_ok != .None || pos_index < 0 {
		return .MalformedGltf
	}

	positions, vertex_count, pos_components, pos_err := gltf_accessor_f32(doc, pos_index, true)
	if pos_err != .None {
		return pos_err
	}

	defer delete(positions, doc.allocator)
	if pos_components != 3 {
		return .MalformedGltf
	}

	get_optional :: proc(
		state: ^Gltf_Build_State,
		attributes: json.Object,
		name: string,
		components: int,
		raw_integers := false,
	) -> (
		values: []f32,
		present: bool,
		err: Asset_Error,
	) {
		index, index_err := gltf_int_field(attributes, name, -1)
		if index_err != .None {
			return nil, false, index_err
		}
		if index < 0 {
			return nil, false, .None
		}

		vals, _, comps, acc_err := gltf_accessor_f32(state.doc, index, raw_integers)
		if acc_err != .None {
			return nil, false, acc_err
		}
		if comps != components {
			delete(vals, state.doc.allocator)
			return nil, false, .MalformedGltf
		}
		return vals, true, .None
	}

	normals, has_normals, normals_err := get_optional(state, attributes, "NORMAL", 3)
	if normals_err != .None {
		return normals_err
	}
	defer if has_normals { delete(normals, doc.allocator) }

	uvs, has_uvs, uvs_err := get_optional(state, attributes, "TEXCOORD_0", 2, true)
	if uvs_err != .None {
		return uvs_err
	}
	defer if has_uvs { delete(uvs, doc.allocator) }

	uv1s, has_uv1s, uv1s_err := get_optional(state, attributes, "TEXCOORD_1", 2, true)
	if uv1s_err != .None {
		return uv1s_err
	}
	defer if has_uv1s { delete(uv1s, doc.allocator) }

	tangents, has_tangents, tangents_err := get_optional(state, attributes, "TANGENT", 4)
	if tangents_err != .None {
		return tangents_err
	}
	defer if has_tangents { delete(tangents, doc.allocator) }

	colors: []f32
	color_components := 0
	{
		color_index, color_index_err := gltf_int_field(attributes, "COLOR_0", -1)
		if color_index_err != .None {
			return color_index_err
		}
		if color_index >= 0 {
			color_vals, color_count, comps, acc_err := gltf_accessor_f32(doc, color_index)
			if acc_err != .None {
				return acc_err
			}
			if (comps != 3 && comps != 4) || color_count != vertex_count {
				delete(color_vals, doc.allocator)
				return .MalformedGltf
			}

			colors = color_vals
			color_components = comps
		}
	}
	defer if colors != nil { delete(colors, doc.allocator) }

	// Static skinning: per-joint skin matrices (joint world x IBM), blended
	// per vertex below. The mesh-node world transform does not apply.
	skin_mats: []vmath.Mat4f
	ibms: []vmath.Mat4f
	joint_values: []u32
	weight_values: []f32
	{
		joints_index, joints_err := gltf_int_field(attributes, "JOINTS_0", -1)
		if joints_err != .None {
			return joints_err
		}

		weights_index, weights_err := gltf_int_field(attributes, "WEIGHTS_0", -1)
		if weights_err != .None {
			return weights_err
		}
		if (joints_index >= 0) != (weights_index >= 0) {
			return .MalformedGltf
		}
		if joints_index >= 0 {
			if skin_index < 0 {
				return .MalformedGltf
			}

			skins, skins_err := gltf_array_field(doc.root, "skins")
			if skins_err != .None {
				return skins_err
			}

			skin, skin_obj_err := gltf_object_at(skins, skin_index)
			if skin_obj_err != .None {
				return skin_obj_err
			}

			joints_field, has_joints_field := gltf_field(skin, "joints")
			if !has_joints_field {
				return .MalformedGltf
			}

			joint_nodes, joints_ok := gltf_as_array(joints_field)
			if !joints_ok || len(joint_nodes) == 0 {
				return .MalformedGltf
			}

			joint_node_indices := make([dynamic]int, 0, len(joint_nodes), context.temp_allocator)
			for entry in joint_nodes {
				jn, jn_ok := gltf_int(entry)
				if !jn_ok || jn < 0 || jn >= len(state.node_worlds) {
					return .MalformedGltf
				}
				append(&joint_node_indices, jn)
			}

			ibm_index, ibm_err := gltf_int_field(skin, "inverseBindMatrices", -1)
			if ibm_err != .None {
				return ibm_err
			}
			if ibm_index >= 0 {
				ibm_values, ibm_count, ibm_read_err := gltf_accessor_mat4s(doc, ibm_index)
				if ibm_read_err != .None {
					return ibm_read_err
				}
				if ibm_count != len(joint_node_indices) {
					delete(ibm_values, doc.allocator)
					return .MalformedGltf
				}
				ibms = ibm_values
			}

			skin_mats = make([]vmath.Mat4f, len(joint_node_indices), doc.allocator)
			for j in 0 ..< len(joint_node_indices) {
				ibm := ibms[j] if ibms != nil else vmath.identity4f()
				skin_mats[j] = vmath.mul_mat_mat(state.node_worlds[joint_node_indices[j]], ibm)
			}

			jv, jc, j_read_err := gltf_accessor_joints(doc, joints_index)
			if j_read_err != .None || jc != vertex_count {
				delete(skin_mats, doc.allocator)
				if ibms != nil {
					delete(ibms, doc.allocator)
				}
				if jv != nil {
					delete(jv, doc.allocator)
				}
				if j_read_err != .None {
					return j_read_err
				}
				return .MalformedGltf
			}

			joint_values = jv
			wv, wc, w_comps, w_read_err := gltf_accessor_f32(doc, weights_index)
			if w_read_err != .None || w_comps != 4 || wc != vertex_count {
				delete(skin_mats, doc.allocator)
				if ibms != nil {
					delete(ibms, doc.allocator)
				}

				delete(joint_values, doc.allocator)
				if wv != nil {
					delete(wv, doc.allocator)
				}
				if w_read_err != .None {
					return w_read_err
				}
				return .MalformedGltf
			}
			weight_values = wv
		}
	}
	defer if skin_mats != nil { delete(skin_mats, doc.allocator) }
	defer if ibms != nil { delete(ibms, doc.allocator) }
	defer if joint_values != nil { delete(joint_values, doc.allocator) }
	defer if weight_values != nil { delete(weight_values, doc.allocator) }
	if has_normals && len(normals) != vertex_count * 3 {
		return .MalformedGltf
	}
	if has_uvs && len(uvs) != vertex_count * 2 {
		return .MalformedGltf
	}
	if has_tangents && len(tangents) != vertex_count * 4 {
		return .MalformedGltf
	}

	// Morph targets: static application into the raw attributes, plus
	// unmorphed base snapshots (bind appends read these) and per-target
	// delta storage for weight animation. Deltas are applied before
	// skinning/world transforms in the loop below.
	prim_morph_count := 0
	prim_morph_start := 0
	prim_morph_normals_complete := true
	prim_morph_tangents_complete := true
	prim_morph_uvs_complete := true
	prim_morph_uv1s_complete := true
	prim_morph_colors_complete := true
	bind_pos_src := positions
	bind_norm_src := normals
	bind_tan_src := tangents
	bind_uv_src := uvs
	bind_uv1_src := uv1s
	bind_color_src := colors
	if len(morph_weights) > 0 {
		if targets_value, has_targets := gltf_field(primitive, "targets"); has_targets {
			targets, targets_ok := gltf_as_array(targets_value)
			if !targets_ok || len(targets) != len(morph_weights) {
				return .MalformedGltf
			}

			prim_morph_count = len(targets)
			prim_morph_start = len(state.morph_pos_deltas)
			base_pos_copy := make([]f32, len(positions), context.temp_allocator)
			copy(base_pos_copy, positions)
			base_norm_copy := make([]f32, len(normals), context.temp_allocator)
			copy(base_norm_copy, normals)
			base_tan_copy := make([]f32, len(tangents), context.temp_allocator)
			copy(base_tan_copy, tangents)
			base_uv_copy := make([]f32, len(uvs), context.temp_allocator)
			copy(base_uv_copy, uvs)
			base_uv1_copy := make([]f32, len(uv1s), context.temp_allocator)
			copy(base_uv1_copy, uv1s)
			base_color_copy := make([]f32, len(colors), context.temp_allocator)
			copy(base_color_copy, colors)

			bind_pos_src = base_pos_copy
			bind_norm_src = base_norm_copy
			bind_tan_src = base_tan_copy
			bind_uv_src = base_uv_copy
			bind_uv1_src = base_uv1_copy
			bind_color_src = base_color_copy
			for ti in 0 ..< len(targets) {
				target, target_ok := gltf_as_object(targets[ti])
				if !target_ok {
					return .MalformedGltf
				}

				weight := morph_weights[ti]
				pvals, p_present, perr := gltf_read_morph_delta_vals(
					state,
					target,
					"POSITION",
					vertex_count,
					3,
				)
				if perr != .None {
					return perr
				}
				if weight != 0 && p_present {
					for i in 0 ..< len(positions) {
						positions[i] += weight * pvals[i]
					}
				}
				if p_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_pos_deltas,
							vmath.Vec3f{pvals[v * 3], pvals[v * 3 + 1], pvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_pos_deltas, vmath.Vec3f{})
					}
				}
				if p_present {
					delete(pvals, doc.allocator)
				}

				nvals, n_present, nerr := gltf_read_morph_delta_vals(
					state,
					target,
					"NORMAL",
					vertex_count,
					3,
				)
				if nerr != .None {
					return nerr
				}
				if !n_present || !has_normals {
					prim_morph_normals_complete = false
				}
				if weight != 0 && has_normals && n_present {
					for i in 0 ..< len(normals) {
						normals[i] += weight * nvals[i]
					}
				}
				if n_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_norm_deltas,
							vmath.Vec3f{nvals[v * 3], nvals[v * 3 + 1], nvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_norm_deltas, vmath.Vec3f{})
					}
				}
				if n_present {
					delete(nvals, doc.allocator)
				}

				tvals, t_present, terr := gltf_read_morph_delta_vals(
					state,
					target,
					"TANGENT",
					vertex_count,
					3,
				)
				if terr != .None {
					return terr
				}
				if !t_present || !has_tangents {
					prim_morph_tangents_complete = false
				}
				if weight != 0 && has_tangents && t_present {
					for v in 0 ..< vertex_count {
						for c in 0 ..< 3 {
							tangents[v * 4 + c] += weight * tvals[v * 3 + c]
						}
					}
				}
				if t_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_tan_deltas,
							vmath.Vec3f{tvals[v * 3], tvals[v * 3 + 1], tvals[v * 3 + 2]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_tan_deltas, vmath.Vec3f{})
					}
				}
				if t_present {
					delete(tvals, doc.allocator)
				}

				uvals, u_present, uerr := gltf_read_morph_delta_vals(
					state,
					target,
					"TEXCOORD_0",
					vertex_count,
					2,
				)
				if uerr != .None {
					return uerr
				}
				if !u_present || !has_uvs {
					prim_morph_uvs_complete = false
				}
				if weight != 0 && has_uvs && u_present {
					for i in 0 ..< len(uvs) {
						uvs[i] += weight * uvals[i]
					}
				}
				if u_present {
					for v in 0 ..< vertex_count {
						append(&state.morph_uv_deltas, vmath.Vec2f{uvals[v * 2], uvals[v * 2 + 1]})
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_uv_deltas, vmath.Vec2f{})
					}
				}
				if u_present {
					delete(uvals, doc.allocator)
				}

				u1vals, u1_present, u1err := gltf_read_morph_delta_vals(
					state,
					target,
					"TEXCOORD_1",
					vertex_count,
					2,
				)
				if u1err != .None {
					return u1err
				}
				if !u1_present || !has_uv1s {
					prim_morph_uv1s_complete = false
				}
				if weight != 0 && has_uv1s && u1_present {
					for i in 0 ..< len(uv1s) {
						uv1s[i] += weight * u1vals[i]
					}
				}
				if u1_present {
					for v in 0 ..< vertex_count {
						append(
							&state.morph_uv1_deltas,
							vmath.Vec2f{u1vals[v * 2], u1vals[v * 2 + 1]},
						)
					}
				} else {
					for _ in 0 ..< vertex_count {
						append(&state.morph_uv1_deltas, vmath.Vec2f{})
					}
				}
				if u1_present {
					delete(u1vals, doc.allocator)
				}

				c_present := false
				cvals: []f32
				if colors != nil {
					cv, present, cerr := gltf_read_morph_delta_vals(
						state,
						target,
						"COLOR_0",
						vertex_count,
						color_components,
					)
					if cerr != .None {
						return cerr
					}

					cvals = cv
					c_present = present
					if !c_present {
						prim_morph_colors_complete = false
					}
				} else {
					prim_morph_colors_complete = false
				}
				if weight != 0 && colors != nil && c_present {
					for v in 0 ..< vertex_count {
						for c in 0 ..< color_components {
							colors[v * color_components + c] +=
								weight * cvals[v * color_components + c]
						}
					}
				}
				for v in 0 ..< vertex_count {
					dc := vmath.Vec4f{}
					if c_present {
						for c in 0 ..< color_components {
							dc[c] = cvals[v * color_components + c]
						}
					}
					append(&state.morph_color_deltas, dc)
				}
				if c_present {
					delete(cvals, doc.allocator)
				}
			}
		}
	}

	normal_rows, determinant := gltf_normal_matrix(world)
	if skin_mats == nil && determinant == 0 {
		return .UnsupportedGltf
	}

	base := len(state.mesh.positions)
	for vertex in 0 ..< vertex_count {
		src := vertex * 3
		transform := world
		skin_weights: [4]f32
		if skin_mats != nil {
			sum: f32
			for c in 0 ..< 4 {
				sum += weight_values[vertex * 4 + c]
			}
			if !(sum > 0) || sum > 1e30 {
				return .MalformedGltf
			}

			blended: vmath.Mat4f
			for c in 0 ..< 4 {
				joint := joint_values[vertex * 4 + c]
				if int(joint) >= len(skin_mats) {
					return .MalformedGltf
				}

				w := weight_values[vertex * 4 + c] / sum
				skin_weights[c] = w
				if w == 0 {
					continue
				}

				m := skin_mats[joint]
				for col in 0 ..< 4 {
					for row in 0 ..< 4 {
						blended[col][row] += m[col][row] * w
					}
				}
			}
			transform = blended
		}

		p := vmath.mul_mat_vec(
			transform,
			{positions[src], positions[src + 1], positions[src + 2], 1},
		)
		append(&state.mesh.positions, vmath.Vec3f{p.x, p.y, p.z})
		if has_uvs {
			append(&state.mesh.uvs, vmath.Vec2f{uvs[vertex * 2], uvs[vertex * 2 + 1]})
			append(
				&state.bind_uvs,
				vmath.Vec2f{bind_uv_src[vertex * 2], bind_uv_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uvs, vmath.Vec2f{0, 0})
			append(&state.bind_uvs, vmath.Vec2f{0, 0})
		}
		if has_uv1s {
			append(&state.mesh.uv1s, vmath.Vec2f{uv1s[vertex * 2], uv1s[vertex * 2 + 1]})
			append(
				&state.bind_uv1s,
				vmath.Vec2f{bind_uv1_src[vertex * 2], bind_uv1_src[vertex * 2 + 1]},
			)
		} else {
			append(&state.mesh.uv1s, vmath.Vec2f{0, 0})
			append(&state.bind_uv1s, vmath.Vec2f{0, 0})
		}
		if has_normals {
			n := vmath.Vec3f{normals[src], normals[src + 1], normals[src + 2]}
			transformed: vmath.Vec3f
			if skin_mats != nil {
				t := vmath.mul_mat_vec(transform, {n.x, n.y, n.z, 0})
				transformed = {t.x, t.y, t.z}
			} else {
				transformed = vmath.Vec3f {
					vmath.dot(normal_rows[0], n),
					vmath.dot(normal_rows[1], n),
					vmath.dot(normal_rows[2], n),
				}
			}
			append(&state.mesh.normals, vmath.normalize(transformed))
		} else {
			append(&state.mesh.normals, vmath.Vec3f{0, 0, 1})
		}
		if has_tangents {
			t_src := vertex * 4
			tangent := vmath.Vec3f{tangents[t_src], tangents[t_src + 1], tangents[t_src + 2]}
			transformed := vmath.mul_mat_vec(transform, {tangent.x, tangent.y, tangent.z, 0})
			handedness := tangents[t_src + 3]
			if skin_mats == nil && determinant < 0 {
				handedness = -handedness
			}

			nt := vmath.normalize(vmath.Vec3f{transformed.x, transformed.y, transformed.z})
			append(&state.mesh.tangents, vmath.Vec4f{nt.x, nt.y, nt.z, handedness})
		}
		if colors != nil {
			c_src := vertex * color_components
			alpha := colors[c_src + 3] if color_components == 4 else f32(1)
			base_alpha := bind_color_src[c_src + 3] if color_components == 4 else f32(1)
			append(
				&state.mesh.colors,
				vmath.Vec4f{colors[c_src], colors[c_src + 1], colors[c_src + 2], alpha},
			)
			append(
				&state.bind_colors,
				vmath.Vec4f {
					bind_color_src[c_src],
					bind_color_src[c_src + 1],
					bind_color_src[c_src + 2],
					base_alpha,
				},
			)
		} else {
			append(&state.mesh.colors, vmath.Vec4f{1, 1, 1, 1})
			append(&state.bind_colors, vmath.Vec4f{1, 1, 1, 1})
		}

		// Bind-pose mirrors (raw local space) for animation re-skinning.
		append(
			&state.bind_positions,
			vmath.Vec3f{bind_pos_src[src], bind_pos_src[src + 1], bind_pos_src[src + 2]},
		)
		if has_normals {
			append(
				&state.bind_normals,
				vmath.Vec3f{bind_norm_src[src], bind_norm_src[src + 1], bind_norm_src[src + 2]},
			)
		} else {
			append(&state.bind_normals, vmath.Vec3f{0, 0, 1})
		}
		if has_tangents {
			bt_src := vertex * 4
			append(
				&state.bind_tangents,
				vmath.Vec4f {
					bind_tan_src[bt_src],
					bind_tan_src[bt_src + 1],
					bind_tan_src[bt_src + 2],
					bind_tan_src[bt_src + 3],
				},
			)
		} else {
			append(&state.bind_tangents, vmath.Vec4f{1, 0, 0, 1})
		}
		if skin_mats != nil {
			for c in 0 ..< 4 {
				append(&state.bind_joints, joint_values[vertex * 4 + c])
				append(&state.bind_weights, skin_weights[c])
			}
		} else {
			for c in 0 ..< 4 {
				append(&state.bind_joints, 0)
				append(&state.bind_weights, f32(1) if c == 0 else f32(0))
			}
		}
	}
	if !has_normals {
		append(&state.needs_normals, [2]int{base, base + vertex_count})
	}
	if !has_tangents {
		state.any_tangent_missing = true
	}

	index_start := len(state.mesh.indices)
	seq: []u32
	seq_vals: []u32
	if indices_value, has_indices := gltf_field(primitive, "indices"); has_indices {
		indices_index, indices_ok := gltf_int(indices_value)
		if !indices_ok {
			return .MalformedGltf
		}

		vals, indices_err := gltf_accessor_indices(doc, indices_index)
		if indices_err != .None {
			return indices_err
		}

		seq_vals = vals
		seq = seq_vals
	} else if prim_mode != 4 {
		seq = make([]u32, vertex_count, context.temp_allocator)
		for i in 0 ..< vertex_count {
			seq[i] = u32(i)
		}
	}
	defer if seq_vals != nil { delete(seq_vals, doc.allocator) }
	for index in seq {
		if int(index) >= vertex_count {
			return .MalformedGltf
		}
	}
	switch prim_mode {
	case 4:
		if seq != nil {
			for index in seq {
				append(&state.mesh.indices, u32(base) + index)
			}
		} else {
			for vertex in 0 ..< vertex_count {
				append(&state.mesh.indices, u32(base + vertex))
			}
		}
	case 5:
		// TRIANGLE_STRIP: alternate winding for odd triangles
		for i in 0 ..< max(0, len(seq) - 2) {
			if i % 2 == 0 {
				append(
					&state.mesh.indices,
					u32(base) + seq[i],
					u32(base) + seq[i + 1],
					u32(base) + seq[i + 2],
				)
			} else {
				append(
					&state.mesh.indices,
					u32(base) + seq[i + 1],
					u32(base) + seq[i],
					u32(base) + seq[i + 2],
				)
			}
		}
	case 6:
		// TRIANGLE_FAN
		for i in 1 ..< max(1, len(seq) - 1) {
			append(
				&state.mesh.indices,
				u32(base) + seq[0],
				u32(base) + seq[i],
				u32(base) + seq[i + 1],
			)
		}
	}

	material_index, material_err := gltf_int_field(primitive, "material", -1)
	if material_err != .None {
		return material_err
	}

	variant_count := 0
	if root_ext_value, has_root_ext := gltf_field(state.doc.root, "extensions"); has_root_ext {
		if root_ext_obj, root_ext_ok := gltf_as_object(root_ext_value); root_ext_ok {
			if root_pl_value, has_root_pl := gltf_field(root_ext_obj, "KHR_materials_variants");
			   has_root_pl {
				if root_pl_obj, root_pl_ok := gltf_as_object(root_pl_value); root_pl_ok {
					if variants_value, has_variants := gltf_field(root_pl_obj, "variants");
					   has_variants {
						if variants_arr, variants_ok := gltf_as_array(variants_value);
						   variants_ok {
							variant_count = len(variants_arr)
						}
					}
				}
			}
		}
	}

	variant_materials: []int
	if variant_count > 0 {
		variant_materials = make([]int, variant_count, context.temp_allocator)
		for vi in 0 ..< variant_count {
			variant_materials[vi] = -1
		}

		materials_count := 0
		if mats, mats_err := gltf_array_field(state.doc.root, "materials"); mats_err == .None {
			materials_count = len(mats)
		}
		if prim_ext_value, has_prim_ext := gltf_field(primitive, "extensions"); has_prim_ext {
			prim_ext_obj, prim_ext_ok := gltf_as_object(prim_ext_value)
			if !prim_ext_ok {
				return .MalformedGltf
			}
			if prim_pl_value, has_prim_pl := gltf_field(prim_ext_obj, "KHR_materials_variants");
			   has_prim_pl {
				prim_pl_obj, prim_pl_ok := gltf_as_object(prim_pl_value)
				if !prim_pl_ok {
					return .MalformedGltf
				}
				if mappings_value, has_mappings := gltf_field(prim_pl_obj, "mappings");
				   has_mappings {
					mappings, mappings_ok := gltf_as_array(mappings_value)
					if !mappings_ok {
						return .MalformedGltf
					}
					for mapping_value in mappings {
						mapping, mapping_ok := gltf_as_object(mapping_value)
						if !mapping_ok {
							return .MalformedGltf
						}

						mat_idx, mat_idx_err := gltf_int_field(mapping, "material", -1)
						if mat_idx_err != .None {
							return mat_idx_err
						}

						var_idx, var_idx_err := gltf_int_field(mapping, "variant", -1)
						if var_idx_err != .None {
							return var_idx_err
						}
						if mat_idx < 0 ||
						   mat_idx >= materials_count ||
						   var_idx < 0 ||
						   var_idx >= variant_count {
							return .MalformedGltf
						}
						if variant_materials[var_idx] >= 0 {
							return .MalformedGltf
						}
						variant_materials[var_idx] = mat_idx
					}
				}
			}
		}
	}
	append(
		&state.records,
		Gltf_Prim_Record {
			vert_start = base,
			vert_count = vertex_count,
			index_start = index_start,
			index_count = len(state.mesh.indices) - index_start,
			material_index = material_index,
			skin_index = skin_index,
			skinned = skin_mats != nil,
			has_normals = has_normals,
			has_tangents = has_tangents,
			node_index = node_index,
			morph_count = prim_morph_count,
			morph_start = prim_morph_start,
			morph_weights = morph_weights,
			morph_normals_complete = prim_morph_normals_complete,
			morph_tangents_complete = prim_morph_tangents_complete,
			morph_uvs_complete = prim_morph_uvs_complete,
			morph_uv1s_complete = prim_morph_uv1s_complete,
			morph_colors_complete = prim_morph_colors_complete,
			variant_materials = variant_materials,
		},
	)
	return .None
}

@(private = "file")
gltf_visit_node :: proc(
	state: ^Gltf_Build_State,
	node_index: int,
	parent_world: vmath.Mat4f,
	depth: int,
) -> Asset_Error {
	if depth > 128 {
		return .MalformedGltf
	}
	for ancestor in state.path {
		if ancestor == node_index {
			return .MalformedGltf
		}
	}

	append(&state.path, node_index)
	defer pop(&state.path)
	return gltf_visit_node_inner(state, node_index, parent_world, depth)
}

@(private = "file")
gltf_visit_node_inner :: proc(
	state: ^Gltf_Build_State,
	node_index: int,
	parent_world: vmath.Mat4f,
	depth: int,
) -> Asset_Error {
	if depth > 128 {
		return .MalformedGltf
	}

	nodes, nodes_err := gltf_array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}

	node, node_err := gltf_object_at(nodes, node_index)
	if node_err != .None {
		return node_err
	}

	local, matrix_err := gltf_node_matrix(node)
	if matrix_err != .None {
		return matrix_err
	}

	world := vmath.mul_mat_mat(parent_world, local)
	if node_index >= 0 && node_index < len(state.node_worlds) {
		state.node_worlds[node_index] = world
	}
	if mesh_value, present := gltf_field(node, "mesh"); present && !state.skip_meshes {
		mesh_index, mesh_ok := gltf_int(mesh_value)
		if !mesh_ok {
			return .MalformedGltf
		}

		skin_index := -1
		if skin_value, skin_present := gltf_field(node, "skin"); skin_present {
			si, si_ok := gltf_int(skin_value)
			if !si_ok {
				return .MalformedGltf
			}
			skin_index = si
		}

		meshes, meshes_err := gltf_array_field(state.doc.root, "meshes")
		if meshes_err != .None {
			return meshes_err
		}

		gltf_mesh, mesh_obj_err := gltf_object_at(meshes, mesh_index)
		if mesh_obj_err != .None {
			return mesh_obj_err
		}

		morph_weights, has_node_weights, nw_err := gltf_weights_field(node)
		if nw_err != .None {
			return nw_err
		}
		if !has_node_weights {
			mesh_weights, _, mw_err := gltf_weights_field(gltf_mesh)
			if mw_err != .None {
				return mw_err
			}
			morph_weights = mesh_weights
		}

		primitives, prim_err := gltf_array_field(gltf_mesh, "primitives")
		if prim_err != .None {
			return prim_err
		}
		for primitive_value in primitives {
			primitive, prim_ok := gltf_as_object(primitive_value)
			if !prim_ok {
				return .MalformedGltf
			}

			prim_err_code := gltf_append_primitive(
				state,
				primitive,
				world,
				skin_index,
				node_index,
				morph_weights,
			)
			if prim_err_code != .None {
				return prim_err_code
			}
		}
	}
	if children_value, present := gltf_field(node, "children"); present {
		children, children_ok := gltf_as_array(children_value)
		if !children_ok {
			return .MalformedGltf
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return .MalformedGltf
			}

			child_err := gltf_visit_node(state, child_index, world, depth + 1)
			if child_err != .None {
				return child_err
			}
		}
	}
	return .None
}

@(private = "file")
gltf_fill_missing_normals :: proc(state: ^Gltf_Build_State) {
	mesh := &state.mesh
	accumulated := make([]vmath.Vec3f, len(mesh.positions), context.temp_allocator)
	for base := 0; base + 3 <= len(mesh.indices); base += 3 {
		i0 := int(mesh.indices[base])
		i1 := int(mesh.indices[base + 1])
		i2 := int(mesh.indices[base + 2])
		face := vmath.cross(
			mesh.positions[i1] - mesh.positions[i0],
			mesh.positions[i2] - mesh.positions[i0],
		)

		accumulated[i0] = accumulated[i0] + face
		accumulated[i1] = accumulated[i1] + face
		accumulated[i2] = accumulated[i2] + face
	}
	for range_pair in state.needs_normals {
		for vertex in range_pair[0] ..< range_pair[1] {
			if vmath.length_squared(accumulated[vertex]) == 0 {
				mesh.normals[vertex] = {0, 0, 1}
			} else {
				mesh.normals[vertex] = vmath.normalize(accumulated[vertex])
			}
		}
	}
}

@(private = "file")
gltf_image_bytes :: proc(
	doc: ^Gltf_Doc,
	image_index: int,
) -> (
	data: []byte,
	owned: bool,
	err: Asset_Error,
) {
	images, images_err := gltf_array_field(doc.root, "images")
	if images_err != .None {
		return nil, false, images_err
	}

	image_obj, obj_err := gltf_object_at(images, image_index)
	if obj_err != .None {
		return nil, false, obj_err
	}
	if view_value, present := gltf_field(image_obj, "bufferView"); present {
		view_index, view_ok := gltf_int(view_value)
		if !view_ok {
			return nil, false, .MalformedGltf
		}

		views, views_err := gltf_array_field(doc.root, "bufferViews")
		if views_err != .None {
			return nil, false, views_err
		}

		view, view_obj_err := gltf_object_at(views, view_index)
		if view_obj_err != .None {
			return nil, false, view_obj_err
		}

		buffer_index, buffer_err := gltf_int_field(view, "buffer", -1)
		if buffer_err != .None || buffer_index < 0 || buffer_index >= len(doc.buffers) {
			return nil, false, .MalformedGltf
		}

		offset, _ := gltf_int_field(view, "byteOffset", 0)
		length, length_err := gltf_int_field(view, "byteLength", -1)
		if length_err != .None || length < 0 {
			return nil, false, .MalformedGltf
		}

		buffer := doc.buffers[buffer_index].data
		if offset < 0 || offset + length > len(buffer) {
			return nil, false, .MalformedGltf
		}
		return buffer[offset:offset + length], false, .None
	}

	uri_value, has_uri := gltf_field(image_obj, "uri")
	if !has_uri {
		return nil, false, .MalformedGltf
	}

	uri, is_string := uri_value.(json.String)
	if !is_string {
		return nil, false, .MalformedGltf
	}
	if strings.has_prefix(string(uri), "data:") {
		decoded, dec_err := gltf_decode_data_uri(string(uri), doc.allocator)
		if dec_err != .None {
			return nil, false, dec_err
		}
		return decoded, true, .None
	}

	path, path_err := gltf_join_relative(doc, string(uri))
	if path_err != .None {
		return nil, false, path_err
	}

	defer delete(path, doc.allocator)
	contents, read_err := os.read_entire_file(path, doc.allocator)
	if read_err != nil {
		return nil, false, .FileNotFound
	}
	return contents, true, .None
}

@(private = "file")
gltf_texture_info_coord :: proc(info: json.Object) -> (int, Asset_Error) {
	// Extension texCoord overrides the texture-info texCoord (spec).
	if ext_value, has_ext := gltf_field(info, "extensions"); has_ext {
		extensions, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			return 0, .MalformedGltf
		}
		if tf_value, has_tf := gltf_field(extensions, "KHR_texture_transform"); has_tf {
			tf, tf_ok := gltf_as_object(tf_value)
			if !tf_ok {
				return 0, .MalformedGltf
			}
			if coord_value, present := gltf_field(tf, "texCoord"); present {
				coord, coord_ok := gltf_int(coord_value)
				if !coord_ok {
					return 0, .MalformedGltf
				}
				if coord < 0 {
					return 0, .MalformedGltf
				}
				return coord, .None
			}
		}
	}

	coord, err := gltf_int_field(info, "texCoord", 0)
	if err != .None {
		return 0, err
	}
	if coord < 0 {
		return 0, .MalformedGltf
	}
	return coord, .None
}

@(private = "file")
gltf_texture_info_transform :: proc(
	info: json.Object,
) -> (
	transform: pbr.Uv_Transform,
	present: bool,
	err: Asset_Error,
) {
	extensions_value, has_ext := gltf_field(info, "extensions")
	if !has_ext {
		return {}, false, .None
	}

	extensions, ext_ok := gltf_as_object(extensions_value)
	if !ext_ok {
		return {}, false, .MalformedGltf
	}

	tf_value, has_tf := gltf_field(extensions, "KHR_texture_transform")
	if !has_tf {
		return {}, false, .None
	}

	tf, tf_ok := gltf_as_object(tf_value)
	if !tf_ok {
		return {}, false, .MalformedGltf
	}

	offset, off_err := gltf_number_array(tf, "offset", 2, {0, 0})
	if off_err != .None {
		return {}, false, off_err
	}

	scale, scale_err := gltf_number_array(tf, "scale", 2, {1, 1})
	if scale_err != .None {
		return {}, false, scale_err
	}

	rotation, rot_err := gltf_factor_number(tf, "rotation", 0)
	if rot_err != .None {
		return {}, false, rot_err
	}
	return {
			offset = {f32(offset[0]), f32(offset[1])},
			rotation = f32(rotation),
			scale = {f32(scale[0]), f32(scale[1])},
		},
		true,
		.None
}

@(private)
gltf_image_pixels_to_u32 :: proc(
	pixels: []byte,
	width, height, channels, depth: int,
	allocator := context.allocator,
) -> (
	result: []u32,
	err: Asset_Error,
) {
	if width <= 0 || height <= 0 {
		return nil, .UnsupportedGltf
	}
	if (channels < 1 || channels > 4) || (depth != 8 && depth != 16) {
		return nil, .UnsupportedGltf
	}

	bytes_per_channel := depth / 8
	if len(pixels) != width * height * channels * bytes_per_channel {
		return nil, .UnsupportedGltf
	}

	result = make([]u32, width * height, allocator)
	for index in 0 ..< width * height {
		src := index * channels * bytes_per_channel
		hi := bytes_per_channel - 1
		gray := pixels[src + hi]
		r, g, b := gray, gray, gray
		a: byte = 255
		if channels == 2 {
			a = pixels[src + bytes_per_channel + hi]
		} else if channels >= 3 {
			r = pixels[src + hi]
			g = pixels[src + bytes_per_channel + hi]
			b = pixels[src + 2 * bytes_per_channel + hi]
			if channels == 4 {
				a = pixels[src + 3 * bytes_per_channel + hi]
			}
		}
		result[index] = u32(a) << 24 | u32(r) << 16 | u32(g) << 8 | u32(b)
	}
	return result, .None
}

@(private = "file")
gltf_load_texture :: proc(
	doc: ^Gltf_Doc,
	texture_info: json.Object,
	color_space: memory.Texture_Color_Space,
) -> (
	memory.Texture2D,
	Asset_Error,
) {
	texture_index, index_err := gltf_int_field(texture_info, "index", -1)
	if index_err != .None || texture_index < 0 {
		return {}, .MalformedGltf
	}

	textures, textures_err := gltf_array_field(doc.root, "textures")
	if textures_err != .None {
		return {}, textures_err
	}

	texture_obj, tex_obj_err := gltf_object_at(textures, texture_index)
	if tex_obj_err != .None {
		return {}, tex_obj_err
	}

	source_index, source_err := gltf_int_field(texture_obj, "source", -1)
	if source_err != .None || source_index < 0 {
		return {}, .MalformedGltf
	}

	wrap_s, wrap_t := memory.Texture_Wrap.Repeat, memory.Texture_Wrap.Repeat
	mag_filter := memory.Texture_Filter.Linear
	min_filter := memory.Texture_Min_Filter.Linear_Mipmap_Linear
	anisotropy := f32(1)
	sampler_index, sampler_err := gltf_int_field(texture_obj, "sampler", -1)
	if sampler_err != .None {
		return {}, sampler_err
	}
	if sampler_index >= 0 {
		samplers, samplers_err := gltf_array_field(doc.root, "samplers")
		if samplers_err != .None {
			return {}, samplers_err
		}

		sampler_obj, sampler_obj_err := gltf_object_at(samplers, sampler_index)
		if sampler_obj_err != .None {
			return {}, sampler_obj_err
		}

		s_err, t_err: Asset_Error
		wrap_s, s_err = gltf_sampler_wrap(sampler_obj, "wrapS")
		if s_err != .None {
			return {}, s_err
		}

		wrap_t, t_err = gltf_sampler_wrap(sampler_obj, "wrapT")
		if t_err != .None {
			return {}, t_err
		}

		mag_value, mag_err := gltf_int_field(sampler_obj, "magFilter", 9729)
		if mag_err != .None {
			return {}, mag_err
		}
		switch mag_value {
		case 9728:
			mag_filter = .Nearest
		case 9729:
			mag_filter = .Linear
		case:
			return {}, .MalformedGltf
		}

		min_value, min_err := gltf_int_field(sampler_obj, "minFilter", 9987)
		if min_err != .None {
			return {}, min_err
		}
		switch min_value {
		case 9728:
			min_filter = .Nearest
		case 9729:
			min_filter = .Linear
		case 9984:
			min_filter = .Nearest_Mipmap_Nearest
		case 9985:
			min_filter = .Nearest_Mipmap_Linear
		case 9986:
			min_filter = .Linear_Mipmap_Nearest
		case 9987:
			min_filter = .Linear_Mipmap_Linear
		case:
			return {}, .MalformedGltf
		}

		aniso_value, aniso_err := gltf_int_field(sampler_obj, "anisotropy", 1)
		if aniso_err != .None {
			return {}, aniso_err
		}
		anisotropy = clamp(f32(aniso_value), 1, 16)
	}

	data, owned, bytes_err := gltf_image_bytes(doc, source_index)
	if bytes_err != .None {
		return {}, bytes_err
	}
	defer if owned { delete(data, doc.allocator) }

	is_png :=
		len(data) >= 4 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G'
	is_jpeg := len(data) >= 2 && data[0] == 0xFF && data[1] == 0xD8
	if is_png {
		if len(data) < 24 {
			return {}, .MalformedImage
		}

		png_width := u32(data[16]) << 24 | u32(data[17]) << 16 | u32(data[18]) << 8 | u32(data[19])
		png_height :=
			u32(data[20]) << 24 | u32(data[21]) << 16 | u32(data[22]) << 8 | u32(data[23])
		if png_width == 0 ||
		   png_height == 0 ||
		   png_width > 16384 ||
		   png_height > 16384 ||
		   u64(png_width) * u64(png_height) > 64_000_000 {
			return {}, .UnsupportedGltf
		}
	}

	decode_storage := make([]byte, len(data) + 8192, doc.allocator)
	defer delete(decode_storage, doc.allocator)
	decode_data := decode_storage[:len(data)]
	copy(decode_data, data)

	img: ^image.Image
	img_err: image.Error
	if is_png {
		img, img_err = png.load_from_bytes(decode_data, {.alpha_add_if_missing}, doc.allocator)
	} else if is_jpeg {
		img, img_err = jpeg.load_from_bytes(decode_data, {.alpha_add_if_missing}, doc.allocator)
	} else {
		return {}, .UnsupportedGltf
	}
	if img_err != nil || img == nil {
		if img != nil {
			if is_png {
				png.destroy(img)
			} else {
				jpeg.destroy(img)
			}
		}
		return {}, .MalformedImage
	}
	defer if is_png { png.destroy(img) } else { jpeg.destroy(img) }

	// load_from_bytes can leave img.width unset; the PNG header in the
	// metadata always carries the coded dimensions.
	width := img.width
	height := img.height
	if is_png {
		if info, ok := img.metadata.(^image.PNG_Info); ok && info != nil {
			if width == 0 {
				width = int(u32(info.header.width))
			}
			if height == 0 {
				height = int(u32(info.header.height))
			}
		}
	}

	pixels, pixels_err := gltf_image_pixels_to_u32(
		img.pixels[:],
		width,
		height,
		img.channels,
		img.depth,
		doc.allocator,
	)
	if pixels_err != .None {
		return {}, pixels_err
	}

	defer delete(pixels, doc.allocator)
	tex, tex_err := memory.texture_init(
		width,
		height,
		pixels,
		.Tiled_4x4,
		color_space,
		doc.allocator,
	)
	if tex_err != .None {
		return {}, map_authored_error(tex_err)
	}

	tex.wrap_s = wrap_s
	tex.wrap_t = wrap_t
	tex.mag_filter = mag_filter
	tex.min_filter = min_filter
	tex.anisotropy = anisotropy
	return tex, .None
}

@(private = "file")
gltf_sampler_wrap :: proc(
	sampler: json.Object,
	key: string,
) -> (
	memory.Texture_Wrap,
	Asset_Error,
) {
	mode, err := gltf_int_field(sampler, key, 10497)
	if err != .None {
		return .Repeat, err
	}
	switch mode {
	case 10497:
		return .Repeat, .None
	case 33071:
		return .Clamp_To_Edge, .None
	case 33648:
		return .Mirrored_Repeat, .None
	}
	return .Repeat, .MalformedGltf
}

@(private = "file")
gltf_factor_number :: proc(obj: json.Object, key: string, fallback: f64) -> (f64, Asset_Error) {
	value, present := gltf_field(obj, key)
	if !present {
		return fallback, .None
	}

	number, ok := gltf_float(value)
	if !ok {
		return 0, .MalformedGltf
	}
	return number, .None
}

@(private = "file")
gltf_decode_material :: proc(
	doc: ^Gltf_Doc,
	material_index: int,
) -> (
	material: Loaded_Pbr_Material,
	err: Asset_Error,
) {
	material.factors = pbr.material_default()
	if material_index < 0 {
		return material, .None
	}

	materials, materials_err := gltf_array_field(doc.root, "materials")
	if materials_err != .None {
		return {}, materials_err
	}

	mat_obj, mat_obj_err := gltf_object_at(materials, material_index)
	if mat_obj_err != .None {
		return {}, mat_obj_err
	}
	if factor_value, present := gltf_field(mat_obj, "emissiveFactor"); present {
		factor, factor_ok := gltf_as_array(factor_value)
		if !factor_ok || len(factor) > 3 {
			return {}, .MalformedGltf
		}

		channels: [3]f64
		for index in 0 ..< len(factor) {
			number, num_ok := gltf_float(factor[index])
			if !num_ok {
				return {}, .MalformedGltf
			}
			channels[index] = number
		}
		// No saturate: emissiveFactor minimum is 0 with no maximum (HDR).
		material.factors.emissive = {f32(channels[0]), f32(channels[1]), f32(channels[2])}
	}
	if info_value, present := gltf_field(mat_obj, "emissiveTexture"); present {
		info, info_ok := gltf_as_object(info_value)
		if !info_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		tex, tex_err := gltf_load_texture(doc, info, .Srgb)
		if tex_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}

		material.emissive_texture = tex
		material.has_emissive_texture = true
		coord, coord_err := gltf_texture_info_coord(info)
		if coord_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, coord_err
		}

		material.factors.emissive_texcoord = coord
		tf, tf_present, tf_err := gltf_texture_info_transform(info)
		if tf_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tf_err
		}
		if tf_present {
			material.factors.emissive_transform = tf
		}
	}
	if info_value, present := gltf_field(mat_obj, "occlusionTexture"); present {
		info, info_ok := gltf_as_object(info_value)
		if !info_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		strength, strength_err := gltf_factor_number(info, "strength", 1)
		if strength_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, strength_err
		}

		material.factors.occlusion_strength = vmath.saturate(f32(strength))
		tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
		if tex_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}

		material.occlusion_texture = tex
		material.has_occlusion_texture = true
		coord, coord_err := gltf_texture_info_coord(info)
		if coord_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, coord_err
		}

		material.factors.occlusion_texcoord = coord
		tf, tf_present, tf_err := gltf_texture_info_transform(info)
		if tf_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tf_err
		}
		if tf_present {
			material.factors.occlusion_transform = tf
		}
	}
	if ds_value, present := gltf_field(mat_obj, "doubleSided"); present {
		ds, ds_ok := ds_value.(json.Boolean)
		if !ds_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		material.factors.double_sided = bool(ds)
	}
	if mode_value, present := gltf_field(mat_obj, "alphaMode"); present {
		mode_name, mode_ok := mode_value.(json.String)
		if !mode_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		switch mode_name {
		case "OPAQUE":
		case "MASK":
			material.factors.alpha_mode = .Mask
		case "BLEND":
			material.factors.alpha_mode = .Blend
		case:
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
	}
	if _, present := gltf_field(mat_obj, "alphaCutoff"); present {
		cutoff, cutoff_err := gltf_factor_number(mat_obj, "alphaCutoff", 0.5)
		if cutoff_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, cutoff_err
		}
		material.factors.alpha_cutoff = vmath.saturate(f32(cutoff))
	}
	if ext_value, present := gltf_field(mat_obj, "extensions"); present {
		extensions, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}
		if coat_value, has_coat := gltf_field(extensions, "KHR_materials_clearcoat"); has_coat {
			coat, coat_ok := gltf_as_object(coat_value)
			if !coat_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			coat_factor, coat_err := gltf_factor_number(coat, "clearcoatFactor", 0)
			if coat_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, coat_err
			}

			material.factors.clearcoat = vmath.saturate(f32(coat_factor))
			coat_rough, coat_rough_err := gltf_factor_number(coat, "clearcoatRoughnessFactor", 0)
			if coat_rough_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, coat_rough_err
			}

			material.factors.clearcoat_roughness = vmath.saturate(f32(coat_rough))
			if info_value, has_info := gltf_field(coat, "clearcoatTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.clearcoat_texture = tex
				material.has_clearcoat_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.clearcoat_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.clearcoat_transform = tf
				}
			}
			if info_value, has_info := gltf_field(coat, "clearcoatRoughnessTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.clearcoat_roughness_texture = tex
				material.has_clearcoat_roughness_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.coat_rough_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.coat_rough_transform = tf
				}
			}
		}
		if spec_value, has_spec := gltf_field(extensions, "KHR_materials_specular"); has_spec {
			spec, spec_ok := gltf_as_object(spec_value)
			if !spec_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			spec_factor, spec_factor_err := gltf_factor_number(spec, "specularFactor", 1)
			if spec_factor_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, spec_factor_err
			}

			material.factors.specular_factor = vmath.saturate(f32(spec_factor))
			if color_value, has_color := gltf_field(spec, "specularColorFactor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}
				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.specular_color_factor = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}
			if info_value, has_info := gltf_field(spec, "specularTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.specular_texture = tex
				material.has_specular_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.specular_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.specular_transform = tf
				}
			}
			if info_value, has_info := gltf_field(spec, "specularColorTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.specular_color_texture = tex
				material.has_specular_color_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.specular_color_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.specular_color_transform = tf
				}
			}
		}
		if sheen_value, has_sheen := gltf_field(extensions, "KHR_materials_sheen"); has_sheen {
			sheen, sheen_ok := gltf_as_object(sheen_value)
			if !sheen_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			if color_value, has_color := gltf_field(sheen, "sheenColorFactor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.sheen_color_factor = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}

			sheen_rough, sheen_rough_err := gltf_factor_number(sheen, "sheenRoughnessFactor", 0)
			if sheen_rough_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, sheen_rough_err
			}

			material.factors.sheen_roughness_factor = vmath.saturate(f32(sheen_rough))
			if info_value, has_info := gltf_field(sheen, "sheenColorTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.sheen_color_texture = tex
				material.has_sheen_color_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.sheen_color_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.sheen_color_transform = tf
				}
			}
			if info_value, has_info := gltf_field(sheen, "sheenRoughnessTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.sheen_roughness_texture = tex
				material.has_sheen_roughness_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.sheen_roughness_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.sheen_roughness_transform = tf
				}
			}
		}
		if aniso_value, has_aniso := gltf_field(extensions, "KHR_materials_anisotropy");
		   has_aniso {
			aniso, aniso_ok := gltf_as_object(aniso_value)
			if !aniso_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			strength, strength_err := gltf_factor_number(aniso, "anisotropyStrength", 0)
			if strength_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, strength_err
			}

			material.factors.anisotropy = vmath.saturate(f32(strength))
			rotation, rotation_err := gltf_factor_number(aniso, "anisotropyRotation", 0)
			if rotation_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, rotation_err
			}

			material.factors.anisotropy_rotation = f32(rotation)
			if info_value, has_info := gltf_field(aniso, "anisotropyTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.anisotropy_texture = tex
				material.has_anisotropy_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.anisotropy_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.anisotropy_transform = tf
				}
			}
		}
		if irid_value, has_irid := gltf_field(extensions, "KHR_materials_iridescence"); has_irid {
			irid, irid_ok := gltf_as_object(irid_value)
			if !irid_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			factor, factor_err := gltf_factor_number(irid, "iridescenceFactor", 0)
			if factor_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, factor_err
			}

			material.factors.iridescence = vmath.saturate(f32(factor))
			ior, ior_err := gltf_factor_number(irid, "iridescenceIor", 1.3)
			if ior_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, ior_err
			}
			if ior < 1 || ior > 3 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_ior = f32(ior)
			thickness_min, tmin_err := gltf_factor_number(irid, "iridescenceThicknessMinimum", 100)
			if tmin_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, tmin_err
			}
			if thickness_min < 0 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_thickness_minimum = f32(thickness_min)
			thickness_max, tmax_err := gltf_factor_number(irid, "iridescenceThicknessMaximum", 400)
			if tmax_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, tmax_err
			}
			if thickness_max < 0 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.iridescence_thickness_maximum = f32(thickness_max)
			if info_value, has_info := gltf_field(irid, "iridescenceTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.iridescence_texture = tex
				material.has_iridescence_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.iridescence_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.iridescence_transform = tf
				}
			}
			if info_value, has_info := gltf_field(irid, "iridescenceThicknessTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.iridescence_thickness_texture = tex
				material.has_iridescence_thickness_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.iridescence_thickness_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.iridescence_thickness_transform = tf
				}
			}
		}
		if trans_value, has_trans := gltf_field(extensions, "KHR_materials_transmission");
		   has_trans {
			trans, trans_ok := gltf_as_object(trans_value)
			if !trans_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			trans_factor, trans_factor_err := gltf_factor_number(trans, "transmissionFactor", 0)
			if trans_factor_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, trans_factor_err
			}

			material.factors.transmission = vmath.saturate(f32(trans_factor))
			if info_value, has_info := gltf_field(trans, "transmissionTexture"); has_info {
				info, info_ok := gltf_as_object(info_value)
				if !info_ok {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				tex, tex_err := gltf_load_texture(doc, info, .Encoded_Bytes)
				if tex_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tex_err
				}

				material.transmission_texture = tex
				material.has_transmission_texture = true
				coord, coord_err := gltf_texture_info_coord(info)
				if coord_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, coord_err
				}

				material.factors.transmission_texcoord = coord
				tf, tf_present, tf_err := gltf_texture_info_transform(info)
				if tf_err != .None {
					loaded_pbr_material_destroy(&material)
					return {}, tf_err
				}
				if tf_present {
					material.factors.transmission_transform = tf
				}
			}
		}
		if vol_value, has_vol := gltf_field(extensions, "KHR_materials_volume"); has_vol {
			vol, vol_ok := gltf_as_object(vol_value)
			if !vol_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			material.factors.attenuation_color = {1, 1, 1}
			if color_value, has_color := gltf_field(vol, "attenuationColor"); has_color {
				color_factor, color_ok := gltf_as_array(color_value)
				if !color_ok || len(color_factor) != 3 {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}

				channels: [3]f64
				for index in 0 ..< 3 {
					number, num_ok := gltf_float(color_factor[index])
					if !num_ok {
						loaded_pbr_material_destroy(&material)
						return {}, .MalformedGltf
					}
					channels[index] = number
				}
				material.factors.attenuation_color = {
					vmath.saturate(f32(channels[0])),
					vmath.saturate(f32(channels[1])),
					vmath.saturate(f32(channels[2])),
				}
			}
			if dist_value, has_dist := gltf_field(vol, "attenuationDistance"); has_dist {
				dist_number, dist_ok := gltf_float(dist_value)
				if !dist_ok || dist_number <= 0 {
					loaded_pbr_material_destroy(&material)
					return {}, .MalformedGltf
				}
				material.factors.attenuation_distance = f32(dist_number)
			}
		}
		if ior_value, has_ior := gltf_field(extensions, "KHR_materials_ior"); has_ior {
			ior_obj, ior_ok := gltf_as_object(ior_value)
			if !ior_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			ior, ior_err := gltf_factor_number(ior_obj, "ior", 1.5)
			if ior_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, ior_err
			}
			if ior < 1 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.ior = f32(ior)
		}
		if es_value, has_es := gltf_field(extensions, "KHR_materials_emissive_strength"); has_es {
			es_obj, es_ok := gltf_as_object(es_value)
			if !es_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			strength, strength_err := gltf_factor_number(es_obj, "emissiveStrength", 1)
			if strength_err != .None {
				loaded_pbr_material_destroy(&material)
				return {}, strength_err
			}
			if strength < 0 {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}

			s := f32(strength)
			e := material.factors.emissive
			material.factors.emissive = {e.x * s, e.y * s, e.z * s}
		}
		if unlit_value, has_unlit := gltf_field(extensions, "KHR_materials_unlit"); has_unlit {
			if _, unlit_ok := gltf_as_object(unlit_value); !unlit_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.unlit = true
		}
	}

	pbr_value, has_pbr := gltf_field(mat_obj, "pbrMetallicRoughness")
	if !has_pbr {
		return material, .None
	}

	pbr_obj, pbr_ok := gltf_as_object(pbr_value)
	if !pbr_ok {
		loaded_pbr_material_destroy(&material)
		return {}, .MalformedGltf
	}
	if factor_value, present := gltf_field(pbr_obj, "baseColorFactor"); present {
		factor, factor_ok := gltf_as_array(factor_value)
		if !factor_ok || len(factor) > 4 {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		channels: [3]f64 = {1, 1, 1}
		for index in 0 ..< min(len(factor), 3) {
			number, num_ok := gltf_float(factor[index])
			if !num_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			channels[index] = number
		}
		material.factors.base_color = {
			vmath.saturate(f32(channels[0])),
			vmath.saturate(f32(channels[1])),
			vmath.saturate(f32(channels[2])),
		}
		if len(factor) == 4 {
			alpha_num, alpha_ok := gltf_float(factor[3])
			if !alpha_ok {
				loaded_pbr_material_destroy(&material)
				return {}, .MalformedGltf
			}
			material.factors.alpha = vmath.saturate(f32(alpha_num))
		}
	}

	metallic, metallic_err := gltf_factor_number(pbr_obj, "metallicFactor", 1)
	if metallic_err != .None {
		loaded_pbr_material_destroy(&material)
		return {}, metallic_err
	}

	material.factors.metallic = vmath.saturate(f32(metallic))
	roughness, roughness_err := gltf_factor_number(pbr_obj, "roughnessFactor", 1)
	if roughness_err != .None {
		loaded_pbr_material_destroy(&material)
		return {}, roughness_err
	}

	material.factors.perceptual_roughness = vmath.saturate(f32(roughness))

	Texture_Slot :: struct {
		key:         string,
		color_space: memory.Texture_Color_Space,
	}

	slots := [3]Texture_Slot {
		{"baseColorTexture", .Srgb},
		{"metallicRoughnessTexture", .Encoded_Bytes},
		{"normalTexture", .Encoded_Bytes},
	}
	for slot, slot_index in slots {
		info_value, present := gltf_field(pbr_obj, slot.key)
		if !present {
			continue
		}

		info, info_ok := gltf_as_object(info_value)
		if !info_ok {
			loaded_pbr_material_destroy(&material)
			return {}, .MalformedGltf
		}

		tex, tex_err := gltf_load_texture(doc, info, slot.color_space)
		if tex_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tex_err
		}

		coord, coord_err := gltf_texture_info_coord(info)
		if coord_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, coord_err
		}

		tf, tf_present, tf_err := gltf_texture_info_transform(info)
		if tf_err != .None {
			loaded_pbr_material_destroy(&material)
			return {}, tf_err
		}
		switch slot_index {
		case 0:
			material.base_color_texture = tex
			material.has_base_color_texture = true
			material.factors.base_texcoord = coord
			if tf_present {
				material.factors.base_transform = tf
			}
		case 1:
			material.metallic_roughness_texture = tex
			material.has_metallic_roughness_texture = true
			material.factors.mr_texcoord = coord
			if tf_present {
				material.factors.mr_transform = tf
			}
		case 2:
			material.normal_map_texture = tex
			material.has_normal_map_texture = true
			material.factors.normal_texcoord = coord
			if tf_present {
				material.factors.normal_transform = tf
			}
		}
	}
	return material, .None
}

@(private = "file")
gltf_camera_node_search :: proc(
	state: ^Gltf_Build_State,
	nodes: json.Array,
	node_index: int,
	depth: int,
	out: ^Gltf_Authored_Camera,
) -> (
	found: bool,
	err: Asset_Error,
) {
	if depth > 128 {
		return false, .None
	}

	node, node_err := gltf_object_at(nodes, node_index)
	if node_err != .None {
		return false, node_err
	}

	camera_index, cam_err := gltf_int_field(node, "camera", -1)
	if cam_err != .None {
		return false, cam_err
	}
	if camera_index >= 0 {
		doc := state.doc
		cameras, cameras_err := gltf_array_field(doc.root, "cameras")
		if cameras_err != .None {
			return false, cameras_err
		}

		cam_obj, cam_obj_err := gltf_object_at(cameras, camera_index)
		if cam_obj_err != .None {
			return false, cam_obj_err
		}

		type_value, has_type := gltf_field(cam_obj, "type")
		type_name, type_ok := type_value.(json.String)
		if !has_type || !type_ok {
			return false, .MalformedGltf
		}
		if type_name == "orthographic" {
			return true, .None
		}
		if type_name != "perspective" {
			return false, .MalformedGltf
		}

		persp_value, has_persp := gltf_field(cam_obj, "perspective")
		persp_obj, persp_ok := gltf_as_object(persp_value)
		if !has_persp || !persp_ok {
			return false, .MalformedGltf
		}

		yfov, yfov_err := gltf_factor_number(persp_obj, "yfov", 0)
		if yfov_err != .None {
			return false, yfov_err
		}
		if yfov <= 0 {
			return false, .MalformedGltf
		}

		znear, znear_err := gltf_factor_number(persp_obj, "znear", 0)
		if znear_err != .None {
			return false, znear_err
		}
		if znear < 0 {
			return false, .MalformedGltf
		}

		zfar, zfar_err := gltf_factor_number(persp_obj, "zfar", 0)
		if zfar_err != .None {
			return false, zfar_err
		}
		if zfar < 0 {
			return false, .MalformedGltf
		}

		world := state.node_worlds[node_index]
		fwd := vmath.mul_mat_vec(world, {0, 0, -1, 0})
		if fwd.x * fwd.x + fwd.y * fwd.y + fwd.z * fwd.z == 0 {
			return true, .None
		}

		out.position = {world[3][0], world[3][1], world[3][2]}
		out.forward = vmath.normalize({fwd.x, fwd.y, fwd.z})
		out.fov_y = f32(yfov)
		out.near = f32(znear)
		out.far = f32(zfar)
		return true, .None
	}
	if children_value, present := gltf_field(node, "children"); present {
		children, children_ok := gltf_as_array(children_value)
		if !children_ok {
			return false, .MalformedGltf
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return false, .MalformedGltf
			}

			child_found, child_err := gltf_camera_node_search(
				state,
				nodes,
				child_index,
				depth + 1,
				out,
			)
			if child_err != .None {
				return false, child_err
			}
			if child_found {
				return true, .None
			}
		}
	}
	return false, .None
}

@(private = "file")
gltf_extract_authored_camera :: proc(
	state: ^Gltf_Build_State,
	roots: json.Array,
	out: ^Gltf_Authored_Camera,
) -> Asset_Error {
	nodes, nodes_err := gltf_array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}
	for root_value in roots {
		root_index, root_ok := gltf_int(root_value)
		if !root_ok {
			return .MalformedGltf
		}

		found, search_err := gltf_camera_node_search(state, nodes, root_index, 0, out)
		if search_err != .None {
			return search_err
		}
		if found {
			return .None
		}
	}
	return .None
}

@(private = "file")
gltf_light_node_search :: proc(
	state: ^Gltf_Build_State,
	nodes: json.Array,
	lights_array: json.Array,
	node_index: int,
	depth: int,
	out: ^[dynamic]Gltf_Light,
) -> Asset_Error {
	if depth > 128 {
		return .None
	}

	node, node_err := gltf_object_at(nodes, node_index)
	if node_err != .None {
		return node_err
	}
	if ext_value, has_ext := gltf_field(node, "extensions"); has_ext {
		ext_obj, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			return .MalformedGltf
		}
		if pl_value, has_pl := gltf_field(ext_obj, "KHR_lights_punctual"); has_pl {
			pl_obj, pl_ok := gltf_as_object(pl_value)
			if !pl_ok {
				return .MalformedGltf
			}

			light_index, light_err := gltf_int_field(pl_obj, "light", -1)
			if light_err != .None {
				return light_err
			}
			if light_index >= 0 {
				light_obj, light_obj_err := gltf_object_at(lights_array, light_index)
				if light_obj_err != .None {
					return light_obj_err
				}

				type_value, has_type := gltf_field(light_obj, "type")
				type_name, type_ok := type_value.(json.String)
				if !has_type || !type_ok {
					return .MalformedGltf
				}

				light: Gltf_Light
				switch type_name {
				case "directional":
					light.kind = .Directional
				case "point":
					light.kind = .Point
				case "spot":
					light.kind = .Spot
				case:
					return .MalformedGltf
				}

				light.color = {1, 1, 1}
				if color_value, has_color := gltf_field(light_obj, "color"); has_color {
					color_factor, color_ok := gltf_as_array(color_value)
					if !color_ok || len(color_factor) != 3 {
						return .MalformedGltf
					}
					channels: [3]f64
					for index in 0 ..< 3 {
						number, num_ok := gltf_float(color_factor[index])
						if !num_ok {
							return .MalformedGltf
						}
						channels[index] = number
					}
					light.color = {
						vmath.saturate(f32(channels[0])),
						vmath.saturate(f32(channels[1])),
						vmath.saturate(f32(channels[2])),
					}
				}

				intensity, intensity_err := gltf_factor_number(light_obj, "intensity", 1)
				if intensity_err != .None {
					return intensity_err
				}
				if intensity < 0 {
					return .MalformedGltf
				}

				light.intensity = f32(intensity)
				range_value, range_err := gltf_factor_number(light_obj, "range", 0)
				if range_err != .None {
					return range_err
				}
				if range_value < 0 {
					return .MalformedGltf
				}
				if light.kind != .Directional {
					light.range = f32(range_value)
				}
				if light.kind == .Spot {
					light.inner_cone = 0.7853982
					light.outer_cone = 1.5707963
					if spot_value, has_spot := gltf_field(light_obj, "spot"); has_spot {
						spot_obj, spot_ok := gltf_as_object(spot_value)
						if !spot_ok {
							return .MalformedGltf
						}

						inner, inner_err := gltf_factor_number(
							spot_obj,
							"innerConeAngle",
							0.7853982,
						)
						if inner_err != .None {
							return inner_err
						}

						outer, outer_err := gltf_factor_number(
							spot_obj,
							"outerConeAngle",
							1.5707963,
						)
						if outer_err != .None {
							return outer_err
						}
						if inner < 0 || outer < inner || outer > 1.5707963 {
							return .MalformedGltf
						}

						light.inner_cone = f32(inner)
						light.outer_cone = f32(outer)
					}
				}

				world := state.node_worlds[node_index]
				light.position = {world[3][0], world[3][1], world[3][2]}
				fwd := vmath.mul_mat_vec(world, {0, 0, -1, 0})
				fwd_vec := vmath.Vec3f{fwd.x, fwd.y, fwd.z}
				light.direction =
					vmath.length_squared(fwd_vec) > 0 ? vmath.normalize(fwd_vec) : vmath.Vec3f{0, 0, -1}
				append(out, light)
			}
		}
	}
	if children_value, present := gltf_field(node, "children"); present {
		children, children_ok := gltf_as_array(children_value)
		if !children_ok {
			return .MalformedGltf
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return .MalformedGltf
			}

			child_err := gltf_light_node_search(
				state,
				nodes,
				lights_array,
				child_index,
				depth + 1,
				out,
			)
			if child_err != .None {
				return child_err
			}
		}
	}
	return .None
}

@(private = "file")
gltf_collect_lights :: proc(
	state: ^Gltf_Build_State,
	roots: json.Array,
	out: ^[dynamic]Gltf_Light,
) -> Asset_Error {
	nodes, nodes_err := gltf_array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}

	lights_array: json.Array
	if ext_value, has_ext := gltf_field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			return .MalformedGltf
		}
		if pl_value, has_pl := gltf_field(ext_obj, "KHR_lights_punctual"); has_pl {
			pl_obj, pl_ok := gltf_as_object(pl_value)
			if !pl_ok {
				return .MalformedGltf
			}
			if lights_value, has_lights := gltf_field(pl_obj, "lights"); has_lights {
				arr, arr_ok := gltf_as_array(lights_value)
				if !arr_ok {
					return .MalformedGltf
				}
				lights_array = arr
			}
		}
	}
	for root_value in roots {
		root_index, root_ok := gltf_int(root_value)
		if !root_ok {
			return .MalformedGltf
		}

		search_err := gltf_light_node_search(state, nodes, lights_array, root_index, 0, out)
		if search_err != .None {
			return search_err
		}
	}
	return .None
}

parse_gltf_bytes :: proc(
	data: []byte,
	base_directory: string,
	allocator := context.allocator,
	authored_camera: ^Gltf_Authored_Camera = nil,
	lights: ^[dynamic]Gltf_Light = nil,
	variant_names: ^[dynamic]string = nil,
) -> (
	submeshes: [dynamic]Gltf_Submesh,
	err: Asset_Error,
) {
	json_data := data
	bin_data: []byte
	is_glb := false
	if len(data) >= 4 && data[0] == 'g' && data[1] == 'l' && data[2] == 'T' && data[3] == 'F' {
		is_glb = true
		if len(data) < 12 {
			return {}, .MalformedGltf
		}

		version := gltf_read_u32(data, 4)
		length := gltf_read_u32(data, 8)
		if version != 2 || length < 12 || int(length) > len(data) {
			return {}, .MalformedGltf
		}

		end := int(length)
		offset := 12
		seen_json := false
		for offset < end {
			if offset + 8 > end {
				return {}, .MalformedGltf
			}

			chunk_length := int(gltf_read_u32(data, offset))
			chunk_type := gltf_read_u32(data, offset + 4)
			if chunk_length < 0 || offset + 8 + chunk_length > end {
				return {}, .MalformedGltf
			}

			chunk := data[offset + 8:offset + 8 + chunk_length]
			if !seen_json {
				if chunk_type != 0x4E4F534A {
					return {}, .MalformedGltf
				}

				json_data = chunk
				seen_json = true
			} else if chunk_type == 0x004E4942 && bin_data == nil {
				bin_data = chunk
			}
			offset += 8 + chunk_length
		}
		if !seen_json {
			return {}, .MalformedGltf
		}
	}

	root_value, parse_err := json.parse_bytes(json_data, .JSON, false, allocator)
	if parse_err != nil {
		return {}, .MalformedGltf
	}

	defer json.destroy_value(root_value, allocator)
	root, root_ok := gltf_as_object(root_value)
	if !root_ok {
		return {}, .MalformedGltf
	}

	doc := Gltf_Doc {
		root           = root,
		base_directory = base_directory,
		allocator      = allocator,
		is_glb         = is_glb,
	}

	defer gltf_doc_destroy(&doc)
	if required_value, present := gltf_field(root, "extensionsRequired"); present {
		required, required_ok := gltf_as_array(required_value)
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

	buffers_err := gltf_resolve_buffers(&doc, bin_data)
	if buffers_err != .None {
		return {}, buffers_err
	}

	state := Gltf_Build_State {
		doc = &doc,
	}

	nodes_array, nodes_err := gltf_array_field(doc.root, "nodes")
	if nodes_err != .None {
		return {}, nodes_err
	}

	state.node_worlds = make([dynamic]vmath.Mat4f, len(nodes_array), allocator)
	for &node_world in state.node_worlds {
		node_world = vmath.identity4f()
	}

	skins_array, skins_err := gltf_array_field(doc.root, "skins")
	has_anims_field := false
	if anims_value, has_anims := gltf_field(doc.root, "animations"); has_anims {
		_, anims_is_array := gltf_as_array(anims_value)
		has_anims_field = anims_is_array
	}
	if skins_err == .None && (len(skins_array) > 0 || has_anims_field) {
		if rig_err := gltf_build_rigs(&state, nodes_array, skins_array, allocator);
		   rig_err != .None {
			gltf_build_destroy(&state)
			return {}, rig_err
		}
	}

	state.bind_positions = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.bind_normals = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.bind_tangents = make([dynamic]vmath.Vec4f, 0, 64, allocator)
	state.bind_joints = make([dynamic]u32, 0, 64, allocator)
	state.bind_weights = make([dynamic]f32, 0, 64, allocator)
	state.morph_pos_deltas = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.morph_norm_deltas = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.morph_tan_deltas = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.bind_uvs = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.bind_uv1s = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.bind_colors = make([dynamic]vmath.Vec4f, 0, 64, allocator)
	state.morph_uv_deltas = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.morph_uv1_deltas = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.morph_color_deltas = make([dynamic]vmath.Vec4f, 0, 64, allocator)

	state.mesh.positions = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.mesh.colors = make([dynamic]vmath.Vec4f, 0, 64, allocator)
	state.mesh.normals = make([dynamic]vmath.Vec3f, 0, 64, allocator)
	state.mesh.uvs = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.mesh.uv1s = make([dynamic]vmath.Vec2f, 0, 64, allocator)
	state.mesh.indices = make([dynamic]u32, 0, 64, allocator)
	state.path = make([dynamic]int, 0, 16, allocator)
	state.records = make([dynamic]Gltf_Prim_Record, 0, 16, allocator)
	scene_index, scene_err := gltf_int_field(root, "scene", 0)
	if scene_err != .None {
		gltf_build_destroy(&state)
		return {}, scene_err
	}

	scenes, scenes_err := gltf_array_field(root, "scenes")
	if scenes_err != .None {
		gltf_build_destroy(&state)
		return {}, scenes_err
	}
	if len(scenes) == 0 {
		gltf_build_destroy(&state)
		return {}, .MalformedGltf
	}

	scene_obj, scene_obj_err := gltf_object_at(scenes, scene_index)
	if scene_obj_err != .None {
		gltf_build_destroy(&state)
		return {}, scene_obj_err
	}

	roots, roots_err := gltf_array_field(scene_obj, "nodes")
	if roots_err != .None {
		gltf_build_destroy(&state)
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
				gltf_build_destroy(&state)
				return {}, .MalformedGltf
			}

			visit_err := gltf_visit_node(&state, root_index, vmath.identity4f(), 0)
			if visit_err != .None {
				gltf_build_destroy(&state)
				return {}, visit_err
			}
		}
	}

	state.skip_meshes = false
	if authored_camera != nil {
		cam_err := gltf_extract_authored_camera(&state, roots, authored_camera)
		if cam_err != .None {
			gltf_build_destroy(&state)
			return {}, cam_err
		}
	}
	if lights != nil {
		lights_err := gltf_collect_lights(&state, roots, lights)
		if lights_err != .None {
			gltf_build_destroy(&state)
			return {}, lights_err
		}
	}
	if variant_names != nil {
		names_err := gltf_extract_variant_names(&state, variant_names)
		if names_err != .None {
			gltf_build_destroy(&state)
			return {}, names_err
		}
	}
	if len(state.mesh.indices) == 0 {
		gltf_build_destroy(&state)
		return {}, .EmptyMesh
	}
	if len(state.needs_normals) > 0 {
		gltf_fill_missing_normals(&state)
	}
	if state.any_tangent_missing {
		if len(state.mesh.tangents) > 0 {
			clear(&state.mesh.tangents)
		}

		state.any_tangent_missing = false
		compute_tangent_frames(&state.mesh)
	}

	delete(state.needs_normals)
	delete(state.path)
	delete(state.node_worlds)

	sub_list := make([dynamic]Gltf_Submesh, 0, 4, allocator)
	bucket_materials := make([dynamic]int, 0, 4, allocator)
	bucket_variant_sigs: [dynamic][]int
	defer delete(bucket_variant_sigs)

	variant_count := 0
	if root_ext_value, has_root_ext := gltf_field(doc.root, "extensions"); has_root_ext {
		if root_ext_obj, root_ext_ok := gltf_as_object(root_ext_value); root_ext_ok {
			if root_pl_value, has_root_pl := gltf_field(root_ext_obj, "KHR_materials_variants");
			   has_root_pl {
				if root_pl_obj, root_pl_ok := gltf_as_object(root_pl_value); root_pl_ok {
					if variants_value, has_variants := gltf_field(root_pl_obj, "variants");
					   has_variants {
						if variants_arr, variants_ok := gltf_as_array(variants_value);
						   variants_ok {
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
			append(&sub_list, Gltf_Submesh{})

			new_mesh := &sub_list[bucket].mesh
			new_mesh.positions = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			new_mesh.normals = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			new_mesh.uvs = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			new_mesh.uv1s = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			new_mesh.tangents = make([dynamic]vmath.Vec4f, 0, 64, allocator)
			new_mesh.colors = make([dynamic]vmath.Vec4f, 0, 64, allocator)
			new_mesh.indices = make([dynamic]u32, 0, 64, allocator)
			sub_list[bucket].bind_uvs = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			sub_list[bucket].bind_uv1s = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			sub_list[bucket].bind_colors = make([dynamic]vmath.Vec4f, 0, 64, allocator)
			sub_list[bucket].morph_uvs = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			sub_list[bucket].morph_uv1s = make([dynamic]vmath.Vec2f, 0, 64, allocator)
			sub_list[bucket].morph_colors = make([dynamic]vmath.Vec4f, 0, 64, allocator)
			sub_list[bucket].bind_positions = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			sub_list[bucket].bind_normals = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			sub_list[bucket].bind_tangents = make([dynamic]vmath.Vec4f, 0, 64, allocator)
			sub_list[bucket].bind_joints = make([dynamic]u32, 0, 64, allocator)
			sub_list[bucket].bind_weights = make([dynamic]f32, 0, 64, allocator)
			sub_list[bucket].morph_positions = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			sub_list[bucket].morph_normals = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			sub_list[bucket].morph_tangents = make([dynamic]vmath.Vec3f, 0, 64, allocator)
			sub_list[bucket].morph_node = -1
			if variant_count > 0 {
				sub_list[bucket].variant_materials = make(
					[dynamic]Loaded_Pbr_Material,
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
		decoded, material_err := gltf_decode_material(&doc, bucket_materials[bi])
		if material_err != .None {
			gltf_submeshes_destroy(&sub_list)
			for ri in 0 ..< len(state.rigs) {
				if !rig_taken[ri] {
					gltf_skin_rig_destroy(state.rigs[ri])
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
			mesh_destroy(&state.mesh)
			return {}, material_err
		}

		sub_list[bi].material = decoded
		{
			variant_err: Asset_Error = .None
			for v in 0 ..< variant_count {
				sig := bucket_variant_sigs[bi]
				if sig[v] < 0 {
					continue
				}

				decoded_v, v_err := gltf_decode_material(&doc, sig[v])
				if v_err != .None {
					variant_err = v_err
					break
				}

				sub_list[bi].variant_materials[v] = decoded_v
				sub_list[bi].variant_present[v] = true
			}
			if variant_err != .None {
				gltf_submeshes_destroy(&sub_list)
				for ri in 0 ..< len(state.rigs) {
					if !rig_taken[ri] {
						gltf_skin_rig_destroy(state.rigs[ri])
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
				mesh_destroy(&state.mesh)
				return {}, variant_err
			}
		}
	}
	for ri in 0 ..< len(state.rigs) {
		if !rig_taken[ri] {
			gltf_skin_rig_destroy(state.rigs[ri])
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
	mesh_destroy(&state.mesh)
	return sub_list, .None
}

load_gltf :: proc(
	path: string,
	allocator := context.allocator,
	authored_camera: ^Gltf_Authored_Camera = nil,
	lights: ^[dynamic]Gltf_Light = nil,
	variant_names: ^[dynamic]string = nil,
) -> (
	submeshes: [dynamic]Gltf_Submesh,
	err: Asset_Error,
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
	return parse_gltf_bytes(data, directory, allocator, authored_camera, lights, variant_names)
}

@(private = "file")
gltf_extract_variant_names :: proc(
	state: ^Gltf_Build_State,
	out: ^[dynamic]string,
) -> Asset_Error {
	if ext_value, has_ext := gltf_field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := gltf_as_object(ext_value)
		if !ext_ok {
			return .MalformedGltf
		}
		if pl_value, has_pl := gltf_field(ext_obj, "KHR_materials_variants"); has_pl {
			pl_obj, pl_ok := gltf_as_object(pl_value)
			if !pl_ok {
				return .MalformedGltf
			}
			if variants_value, has_variants := gltf_field(pl_obj, "variants"); has_variants {
				variants_arr, variants_ok := gltf_as_array(variants_value)
				if !variants_ok {
					return .MalformedGltf
				}
				for entry_value in variants_arr {
					entry, entry_ok := gltf_as_object(entry_value)
					if !entry_ok {
						return .MalformedGltf
					}

					name_value, has_name := gltf_field(entry, "name")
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

gltf_submesh_variant_material :: proc(
	sub: ^Gltf_Submesh,
	variant_index: int,
) -> (
	material: ^Loaded_Pbr_Material,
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

gltf_submeshes_destroy :: proc(submeshes: ^[dynamic]Gltf_Submesh) {
	for i in 0 ..< len(submeshes^) {
		mesh_destroy(&submeshes^[i].mesh)
		loaded_pbr_material_destroy(&submeshes^[i].material)
		for &vm in submeshes^[i].variant_materials {
			loaded_pbr_material_destroy(&vm)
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
			gltf_skin_rig_destroy(submeshes^[i].skin_rig)
		}
	}
	delete(submeshes^)
}
