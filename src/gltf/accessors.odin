package gltf

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "src:asset"
import "src:logs"
import "src:vmath"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is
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

// Most elements an accessor without a buffer view, all zeros and sparse
// overrides, may declare.
@(private = "file")
MAX_UNBACKED_COUNT :: 1 << 24

@(private, rodata)
ACCESSOR_TYPE_NAMES := [4]string{"SCALAR", "VEC2", "VEC3", "VEC4"}

@(private = "file")
component_count :: proc(type_name: string) -> (int, asset.Error) {
	if index, found := name_value(ACCESSOR_TYPE_NAMES[:], type_name); found {
		return index + 1, .None
	}
	if strings.has_prefix(type_name, "MAT") {
		return 0, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"accessor type %q is a matrix, which is supported only for inverse bind matrices",
			type_name,
		)
	}
	return 0, asset.fail(
		.Gltf,
		.MalformedGltf,
		"accessor type %q is not one of SCALAR, VEC2, VEC3, VEC4",
		type_name,
	)
}

@(private = "file")
accessor_info :: proc(doc: ^Doc, index: int) -> (info: Accessor_Info, err: asset.Error) {
	arr := array_field(doc.root, "accessors") or_return
	accessor := object_at(arr, index) or_return
	component_type := int_field(accessor, "componentType", -1) or_return
	component_size, size_ok := component_size(component_type)
	if !size_ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: componentType %d is not one of 5120 to 5126 (-1 is missing)", index, component_type)
	}

	info.component_type = component_type
	info.component_size = component_size
	type_value, has_type := field(accessor, "type")
	if !has_type {
		return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: \"type\" is missing, must be SCALAR, VEC2, VEC3 or VEC4", index)
	}

	type_name, is_string := type_value.(json.String)
	if !is_string {
		return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: \"type\" is not a string, must be SCALAR, VEC2, VEC3 or VEC4", index)
	}

	components := component_count(string(type_name)) or_return
	info.components = components
	count := int_field(accessor, "count", -1) or_return
	if count < 1 {
		return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: count %d must be at least 1 (-1 is missing)", index, count)
	}

	info.count = count
	if buffer, decoded := doc.decoded_accessors[index]; decoded {
		info.buffer_index = buffer
		info.stride = component_size * components
		if normalized_value, present := field(accessor, "normalized"); present {
			normalized, is_bool := normalized_value.(json.Boolean)
			if !is_bool {
				return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d (Draco decoded): \"normalized\" is %v, must be true or false", index, normalized_value)
			}
			info.normalized = bool(normalized)
		}
		return info, .None
	}

	view_index := int_field(accessor, "bufferView", -1) or_return
	if view_index < 0 {
		// No bytes back these elements, so nothing else bounds their number.
		if count > MAX_UNBACKED_COUNT {
			return {}, asset.fail(.Gltf, .UnsupportedGltf, "accessor %d: count %d without a bufferView is above the limit of %d", index, count, MAX_UNBACKED_COUNT)
		}
		if _, has_sparse := field(accessor, "sparse"); !has_sparse {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: has neither a bufferView nor sparse data for its %d elements", index, count)
		}

		info.buffer_index = -1
		info.offset = 0
		info.stride = component_size * components
		if normalized_value, present := field(accessor, "normalized"); present {
			normalized, is_bool := normalized_value.(json.Boolean)
			if !is_bool {
				return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d (no bufferView): \"normalized\" is %v, must be true or false", index, normalized_value)
			}
			info.normalized = bool(normalized)
		}
		return info, .None
	}

	views := array_field(doc.root, "bufferViews") or_return
	view := object_at(views, view_index) or_return
	buffer_index, view_offset := view_source(doc, view_index, view) or_return
	info.buffer_index = buffer_index
	accessor_offset, offset_err := int_field(accessor, "byteOffset", 0)
	if offset_err != .None {
		logs.warn(
			.Gltf,
			"accessor %d: byteOffset is not a whole number, reading from 0 instead",
			index,
		)
	}
	info.offset = view_offset + accessor_offset
	stride_value, has_stride := field(view, "byteStride")
	if has_stride {
		stride, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride <= 0 {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: byteStride of bufferView %d is %v, must be a whole number of bytes above 0", index, view_index, stride_value)
		}
		info.stride = stride
	} else {
		info.stride = component_size * components
	}
	if normalized_value, present := field(accessor, "normalized"); present {
		normalized, is_bool := normalized_value.(json.Boolean)
		if !is_bool {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: \"normalized\" is %v, must be true or false", index, normalized_value)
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
// or an end past the buffer is malformed. A count of zero underflows to a huge
// end and is rejected too.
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
	allocator := context.allocator,
) -> (
	values: []f32,
	count: int,
	components: int,
	err: asset.Error,
) {
	info := accessor_info(doc, index) or_return
	raw_ok := raw_integers && info.component_type >= 5120 && info.component_type <= 5123
	if info.component_type != 5126 && !info.normalized && !raw_ok {
		return nil, 0, 0, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"accessor %d: componentType %d must be 5126 (float) or normalized (plain 8 and 16 bit integers allowed here: %v)",
			index,
			info.component_type,
			raw_integers,
		)
	}

	packed := info.component_size * info.components
	// Checked before anything is sized by a count the file claims.
	if info.buffer_index >= 0 &&
	   !accessor_in_bounds(
			   doc.buffers[info.buffer_index].data,
			   info.offset,
			   info.count,
			   info.stride,
			   packed,
		   ) {
		return nil, 0, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"accessor %d: %d elements of %d bytes, stride %d, from offset %d do not fit in a buffer of %d bytes",
			index,
			info.count,
			packed,
			info.stride,
			info.offset,
			len(doc.buffers[info.buffer_index].data),
		)
	}

	values = make([]f32, info.count * info.components, allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + packed > len(buffer) {
				delete(values, allocator)
				return nil, 0, 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"accessor %d: element %d at byte %d, %d bytes long, is outside the buffer of %d bytes",
					index,
					element,
					base,
					packed,
					len(buffer),
				)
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
		delete(values, allocator)
		return nil, 0, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, allocator)
				return nil, 0, 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"accessor %d: sparse index %d (entry %d) must be below the accessor count %d",
					index,
					sidx[i],
					i,
					info.count,
				)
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
accessor_indices :: proc(doc: ^Doc, index: int, allocator := context.allocator) -> (values: []u32, err: asset.Error) {
	info := accessor_info(doc, index) or_return
	if info.components != 1 {
		return nil, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"index accessor %d: has %d components per element, must be 1 (SCALAR)",
			index,
			info.components,
		)
	}
	switch info.component_type {
	case 5121, 5123, 5125:
	case:
		return nil, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"index accessor %d: componentType %d is not one of 5121, 5123, 5125",
			index,
			info.component_type,
		)
	}
	if info.normalized {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"index accessor %d: normalized is %v, must be false for indices",
			index,
			info.normalized,
		)
	}
	if info.buffer_index >= 0 &&
	   !accessor_in_bounds(
			   doc.buffers[info.buffer_index].data,
			   info.offset,
			   info.count,
			   info.stride,
			   info.component_size,
		   ) {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"index accessor %d: %d indices of %d bytes, stride %d, from offset %d do not fit in a buffer of %d bytes",
			index,
			info.count,
			info.component_size,
			info.stride,
			info.offset,
			len(doc.buffers[info.buffer_index].data),
		)
	}

	values = make([]u32, info.count, allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + info.component_size > len(buffer) {
				delete(values, allocator)
				return nil, asset.fail(
					.Gltf,
					.MalformedGltf,
					"index accessor %d: element %d at byte %d, %d bytes long, is outside the buffer of %d bytes",
					index,
					element,
					base,
					info.component_size,
					len(buffer),
				)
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
		delete(values, allocator)
		return nil, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, allocator)
				return nil, asset.fail(
					.Gltf,
					.MalformedGltf,
					"index accessor %d: sparse index %d (entry %d) must be below the accessor count %d",
					index,
					sidx[i],
					i,
					info.count,
				)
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
accessor_joints :: proc(doc: ^Doc, index: int, allocator := context.allocator) -> (values: []u32, count: int, err: asset.Error) {
	info := accessor_info(doc, index) or_return
	if info.components != 4 {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: has %d components per element, must be 4 (VEC4)",
			index,
			info.components,
		)
	}
	switch info.component_type {
	case 5121, 5123:
	case:
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: componentType %d is not one of 5121, 5123",
			index,
			info.component_type,
		)
	}
	if info.normalized {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: normalized is %v, must be false for joints",
			index,
			info.normalized,
		)
	}

	packed := info.component_size * info.components
	if info.buffer_index >= 0 &&
	   !accessor_in_bounds(
			   doc.buffers[info.buffer_index].data,
			   info.offset,
			   info.count,
			   info.stride,
			   packed,
		   ) {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: %d elements of %d bytes, stride %d, from offset %d do not fit in a buffer of %d bytes",
			index,
			info.count,
			packed,
			info.stride,
			info.offset,
			len(doc.buffers[info.buffer_index].data),
		)
	}

	values = make([]u32, info.count * info.components, allocator)
	if info.buffer_index >= 0 {
		buffer := doc.buffers[info.buffer_index].data
		for element in 0 ..< info.count {
			base := info.offset + element * info.stride
			if base < 0 || base + packed > len(buffer) {
				delete(values, allocator)
				return nil, 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"joint accessor %d: element %d at byte %d, %d bytes long, is outside the buffer of %d bytes",
					index,
					element,
					base,
					packed,
					len(buffer),
				)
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
		delete(values, allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= info.count {
				delete(values, allocator)
				return nil, 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"joint accessor %d: sparse index %d (entry %d) must be below the accessor count %d",
					index,
					sidx[i],
					i,
					info.count,
				)
			}

			dst := int(sidx[i]) * info.components
			for component in 0 ..< info.components {
				at := i * packed + component * info.component_size
				if info.component_type == 5121 {
					values[dst + component] = u32(svals[at])
				} else {
					values[dst + component] = u32(read_u16(svals, at))
				}
			}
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
	allocator := context.allocator,
) -> (
	values: []vmath.Mat4,
	count: int,
	err: asset.Error,
) {
	accessors := array_field(doc.root, "accessors") or_return
	accessor := object_at(accessors, index) or_return
	component_type := int_field(accessor, "componentType", -1) or_return
	type_value, has_type := field(accessor, "type")
	type_name, type_ok := type_value.(json.String)
	if component_type != 5126 || !has_type || !type_ok || type_name != "MAT4" {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: componentType %d and type %q must be 5126 (float) and MAT4",
			index,
			component_type,
			type_name,
		)
	}

	count_value := int_field(accessor, "count", -1) or_return
	if count_value < 1 {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: count %d must be at least 1 (-1 is missing)",
			index,
			count_value,
		)
	}

	view_index := int_field(accessor, "bufferView", -1) or_return
	if view_index < 0 {
		if _, has_sparse := field(accessor, "sparse"); !has_sparse {
			return nil, 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"matrix accessor %d: has neither a bufferView nor sparse data for its %d matrices",
				index,
				count_value,
			)
		}
		if count_value > MAX_UNBACKED_COUNT {
			return nil, 0, asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"matrix accessor %d: count %d without a bufferView is above the limit of %d",
				index,
				count_value,
				MAX_UNBACKED_COUNT,
			)
		}

		values = make([]vmath.Mat4, count_value, allocator)
		for i in 0 ..< count_value {
			values[i] = vmath.IDENTITY
		}

		sidx, svals, serr := sparse_override_data(doc, index, 64)
		if serr != .None {
			delete(values, allocator)
			return nil, 0, serr
		}
		if sidx != nil {
			defer delete(sidx, doc_scratch_allocator(doc))
			for i in 0 ..< len(sidx) {
				if int(sidx[i]) >= count_value {
					delete(values, allocator)
					return nil, 0, asset.fail(
						.Gltf,
						.MalformedGltf,
						"matrix accessor %d (no bufferView): sparse index %d (entry %d) must be below the accessor count %d",
						index,
						sidx[i],
						i,
						count_value,
					)
				}
				mem.copy(raw_data(values[sidx[i]:][:1]), raw_data(svals[i * 64:][:64]), 64)
			}
		}
		return values, count_value, .None
	}

	views := array_field(doc.root, "bufferViews") or_return
	view := object_at(views, view_index) or_return
	buffer_index, view_offset := view_source(doc, view_index, view) or_return
	accessor_offset, offset_err := int_field(accessor, "byteOffset", 0)
	if offset_err != .None {
		logs.warn(
			.Gltf,
			"matrix accessor %d: byteOffset is not a whole number, reading from 0 instead",
			index,
		)
	}
	offset := view_offset + accessor_offset
	stride := 64
	if stride_value, has_stride := field(view, "byteStride"); has_stride {
		stride_ok_value, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride_ok_value <= 0 {
			return nil, 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"matrix accessor %d: byteStride of bufferView %d is %v, must be a whole number of bytes above 0",
				index,
				view_index,
				stride_value,
			)
		}
		stride = stride_ok_value
	}

	buffer := doc.buffers[buffer_index].data
	if offset < 0 {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: byte offset %d (view %d + accessor %d) must not be negative",
			index,
			offset,
			view_offset,
			accessor_offset,
		)
	}

	end := u64(offset) + u64(count_value - 1) * u64(stride) + 64
	if end > u64(len(buffer)) {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: %d matrices, stride %d, from offset %d end at byte %d of a buffer of %d bytes",
			index,
			count_value,
			stride,
			offset,
			end,
			len(buffer),
		)
	}

	values = make([]vmath.Mat4, count_value, allocator)
	for element in 0 ..< count_value {
		base := offset + element * stride
		if base < 0 || base + 64 > len(buffer) {
			delete(values, allocator)
			return nil, 0, asset.fail(
				.Gltf,
				.MalformedGltf,
				"matrix accessor %d: matrix %d at byte %d, 64 bytes long, is outside the buffer of %d bytes",
				index,
				element,
				base,
				len(buffer),
			)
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
		delete(values, allocator)
		return nil, 0, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= count_value {
				delete(values, allocator)
				return nil, 0, asset.fail(
					.Gltf,
					.MalformedGltf,
					"matrix accessor %d: sparse index %d (entry %d) must be below the accessor count %d",
					index,
					sidx[i],
					i,
					count_value,
				)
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
	allocator := context.allocator,
) -> (
	values: []f32,
	present: bool,
	err: asset.Error,
) {
	index, index_err := int_field(attributes, name, -1)
	if index_err != .None {
		return nil, false, index_err
	}
	if index < 0 {
		return nil, false, .None
	}

	vals, _, comps, acc_err := accessor_f32(state.doc, index, raw_integers, allocator)
	if acc_err != .None {
		logs.debug(.Gltf, "in attribute %s, accessor %d", name, index)
		return nil, false, acc_err
	}
	if comps != components {
		delete(vals, allocator)
		return nil, false, asset.fail(
			.Gltf,
			.MalformedGltf,
			"attribute %s: accessor %d has %d components per element, must be %d",
			name,
			index,
			comps,
			components,
		)
	}
	return vals, true, .None
}
