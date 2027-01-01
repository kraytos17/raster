package document

import "base:runtime"
import "core:encoding/json"
import "core:mem"
import "core:strings"
import "src:asset"
import "src:logs"
import "src:vmath"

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

@(rodata)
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
	type_value, has_type := accessor["type"]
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
		if normalized_value, present := accessor["normalized"]; present {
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
		if _, has_sparse := accessor["sparse"]; !has_sparse {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: has neither a bufferView nor sparse data for its %d elements", index, count)
		}

		info.buffer_index = -1
		info.offset = 0
		info.stride = component_size * components
		if normalized_value, present := accessor["normalized"]; present {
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
	stride_value, has_stride := view["byteStride"]
	if has_stride {
		stride, stride_ok := gltf_int(stride_value)
		if !stride_ok || stride <= 0 {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: byteStride of bufferView %d is %v, must be a whole number of bytes above 0", index, view_index, stride_value)
		}
		info.stride = stride
	} else {
		info.stride = component_size * components
	}
	if normalized_value, present := accessor["normalized"]; present {
		normalized, is_bool := normalized_value.(json.Boolean)
		if !is_bool {
			return {}, asset.fail(.Gltf, .MalformedGltf, "accessor %d: \"normalized\" is %v, must be true or false", index, normalized_value)
		}
		info.normalized = bool(normalized)
	}
	return info, .None
}

@(private = "file")
Component_Type :: enum u16 {
	I8 = 5120,
	U8,
	I16,
	U16,
	I32,
	U32,
	F32,
}

@(private = "file")
Accessor_Type :: enum u8 {
	Scalar = 1,
	Vec2   = 2,
	Vec3   = 3,
	Vec4   = 4,
	Mat4   = 16,
}

// A resolved accessor. Nil data means unbacked: every element is zero
// unless sparse overrides say otherwise.
@(private = "file")
Accessor :: struct {
	data:       []byte,
	offset:     int,
	stride:     int,
	count:      int,
	type:       Accessor_Type,
	component:  Component_Type,
	normalized: bool,
	// No bufferView: every element reads as zero. An empty buffer behind a view
	// is not this, and fails the bounds check.
	unbacked:   bool,
}

@(private = "file")
accessor_components :: proc(a: Accessor) -> int {
	return int(a.type)
}

@(private = "file")
component_type_size :: proc(component: Component_Type) -> int {
	switch component {
	case .I8, .U8:
		return 1
	case .I16, .U16:
		return 2
	case .I32, .U32, .F32:
		return 4
	}
	return 4
}

@(private = "file")
read_component_f32 :: proc(data: []byte, offset: int, a: Accessor) -> f32 {
	switch a.component {
	case .F32:
		return read_f32(data, offset)
	case .U8:
		if !a.normalized {
			return f32(data[offset])
		}
		return f32(data[offset]) / 255
	case .U16:
		if !a.normalized {
			return f32(read_u16(data, offset))
		}
		return f32(read_u16(data, offset)) / 65535
	case .U32:
		return f32(read_u32(data, offset)) / 4294967295
	case .I8:
		value := i8(data[offset])
		if !a.normalized {
			return f32(value)
		}
		return max(f32(value) / 127, -1)
	case .I16:
		value := i16(read_u16(data, offset))
		if !a.normalized {
			return f32(value)
		}
		return max(f32(value) / 32767, -1)
	case .I32:
		value := cast(i32)read_u32(data, offset)
		return max(f32(value) / 2147483647, -1)
	}
	return 0
}

// Resolves an accessor to its bytes. MAT4 accessors take the matrix branch
// (accessor_info rejects matrix types); everything else goes through it.
@(private = "file")
accessor_open :: proc(doc: ^Doc, index: int) -> (a: Accessor, err: asset.Error) {
	arr := array_field(doc.root, "accessors") or_return
	accessor := object_at(arr, index) or_return
	type_value, has_type := accessor["type"]
	type_name, type_ok := type_value.(json.String)
	if has_type && type_ok && type_name == "MAT4" {
		component_type := int_field(accessor, "componentType", -1) or_return
		if component_type != 5126 {
			return {}, asset.fail(.Gltf, .MalformedGltf, "matrix accessor %d: componentType %d and type %q must be 5126 (float) and MAT4", index, component_type, type_name)
		}

		count_value := int_field(accessor, "count", -1) or_return
		a.count = count_value
		a.type = .Mat4
		a.component = .F32
		view_index := int_field(accessor, "bufferView", -1) or_return
		if view_index < 0 {
			if _, has_sparse := accessor["sparse"]; !has_sparse {
				return {}, asset.fail(.Gltf, .MalformedGltf, "matrix accessor %d: has neither a bufferView nor sparse data for its %d matrices", index, count_value)
			}
			if count_value > MAX_UNBACKED_COUNT {
				return {}, asset.fail(.Gltf, .UnsupportedGltf, "matrix accessor %d: count %d without a bufferView is above the limit of %d", index, count_value, MAX_UNBACKED_COUNT)
			}

			a.stride = 64
			a.unbacked = true
			return a, .None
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

		a.data = doc.buffers[buffer_index].data
		a.offset = view_offset + accessor_offset
		a.stride = 64
		if stride_value, has_stride := view["byteStride"]; has_stride {
			stride_int, stride_ok := gltf_int(stride_value)
			if !stride_ok || stride_int <= 0 {
				return {}, asset.fail(.Gltf, .MalformedGltf, "matrix accessor %d: byteStride of bufferView %d is %v, must be a whole number of bytes above 0", index, view_index, stride_value)
			}
			a.stride = stride_int
		}
		return a, .None
	}

	info := accessor_info(doc, index) or_return
	a.offset = info.offset
	a.stride = info.stride
	a.count = info.count
	a.type = Accessor_Type(info.components)
	a.component = Component_Type(info.component_type)
	a.normalized = info.normalized
	if info.buffer_index >= 0 {
		a.data = doc.buffers[info.buffer_index].data
	} else {
		a.unbacked = true
	}
	return a, .None
}

@(private = "file")
convert_f32_values :: proc(a: Accessor, data: []byte, base: int, dst: []f32, element: int) {
	comps := accessor_components(a)
	size := component_type_size(a.component)
	for c in 0 ..< comps {
		dst[element * comps + c] = read_component_f32(data, base + c * size, a)
	}
}

@(private = "file")
convert_index_values :: proc(a: Accessor, data: []byte, base: int, dst: []u32, element: int) {
	switch a.component {
	case .U8:
		dst[element] = u32(data[base])
	case .U16:
		dst[element] = u32(read_u16(data, base))
	case .U32:
		dst[element] = read_u32(data, base)
	case .I8, .I16, .I32, .F32:
	}
}

@(private = "file")
convert_joint_values :: proc(a: Accessor, data: []byte, base: int, dst: []u32, element: int) {
	comps := accessor_components(a)
	size := component_type_size(a.component)
	for c in 0 ..< comps {
		at := base + c * size
		if a.component == .U8 {
			dst[element * comps + c] = u32(data[at])
		} else {
			dst[element * comps + c] = u32(read_u16(data, at))
		}
	}
}

// The one decode loop: bounds pre-check, base elements, sparse overrides.
// `label` and `noun` name the accessor kind in messages ("accessor" /
// "index accessor" / "joint accessor", "elements" / "indices").
@(private = "file")
decode_accessor :: proc(
	$T: typeid,
	doc: ^Doc,
	index: int,
	a: Accessor,
	total: int,
	packed: int,
	label: string,
	noun: string,
	allocator: runtime.Allocator,
	$convert: proc(a: Accessor, data: []byte, base: int, dst: []T, element: int),
) -> (
	values: []T,
	err: asset.Error,
) {
	if !a.unbacked && !accessor_in_bounds(a.data, a.offset, a.count, a.stride, packed) {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"%s %d: %d %s of %d bytes, stride %d, from offset %d do not fit in a buffer of %d bytes",
			label,
			index,
			a.count,
			noun,
			packed,
			a.stride,
			a.offset,
			len(a.data),
		)
	}

	values = make([]T, total, allocator)
	if !a.unbacked {
		for element in 0 ..< a.count {
			base := a.offset + element * a.stride
			if base < 0 || base + packed > len(a.data) {
				delete(values, allocator)
				return nil, asset.fail(
					.Gltf,
					.MalformedGltf,
					"%s %d: element %d at byte %d, %d bytes long, is outside the buffer of %d bytes",
					label,
					index,
					element,
					base,
					packed,
					len(a.data),
				)
			}
			convert(a, a.data, base, values, element)
		}
	}

	sidx, svals, serr := sparse_override_data(doc, index, packed)
	if serr != .None {
		delete(values, allocator)
		return nil, serr
	}
	if sidx != nil {
		defer delete(sidx, doc_scratch_allocator(doc))
		for i in 0 ..< len(sidx) {
			if int(sidx[i]) >= a.count {
				delete(values, allocator)
				return nil, asset.fail(
					.Gltf,
					.MalformedGltf,
					"%s %d: sparse index %d (entry %d) must be below the accessor count %d",
					label,
					index,
					sidx[i],
					i,
					a.count,
				)
			}
			convert(a, svals, i * packed, values, int(sidx[i]))
		}
	}
	return values, .None
}

@(private = "file")
matrix_accessor_error :: proc() -> asset.Error {
	return asset.fail(
		.Gltf,
		.UnsupportedGltf,
		"accessor type %q is a matrix, which is supported only for inverse bind matrices",
		"MAT4",
	)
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
	a := accessor_open(doc, index) or_return
	if a.type == .Mat4 {
		return nil, 0, 0, matrix_accessor_error()
	}

	raw_ok := raw_integers && a.component >= .I8 && a.component <= .U16
	if a.component != .F32 && !a.normalized && !raw_ok {
		return nil, 0, 0, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"accessor %d: componentType %d must be 5126 (float) or normalized (plain 8 and 16 bit integers allowed here: %v)",
			index,
			int(a.component),
			raw_integers,
		)
	}

	comps := accessor_components(a)
	packed := component_type_size(a.component) * comps
	values, err = decode_accessor(
		f32,
		doc,
		index,
		a,
		a.count * comps,
		packed,
		"accessor",
		"elements",
		allocator,
		convert_f32_values,
	)
	if err != .None {
		return nil, 0, 0, err
	}
	return values, a.count, comps, .None
}

accessor_indices :: proc(
	doc: ^Doc,
	index: int,
	allocator := context.allocator,
) -> (
	values: []u32,
	err: asset.Error,
) {
	a := accessor_open(doc, index) or_return
	if a.type == .Mat4 {
		return nil, matrix_accessor_error()
	}
	if accessor_components(a) != 1 {
		return nil, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"index accessor %d: has %d components per element, must be 1 (SCALAR)",
			index,
			accessor_components(a),
		)
	}
	switch a.component {
	case .U8, .U16, .U32:
	case .I8, .I16, .I32, .F32:
		return nil, asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"index accessor %d: componentType %d is not one of 5121, 5123, 5125",
			index,
			int(a.component),
		)
	}
	if a.normalized {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"index accessor %d: normalized is %v, must be false for indices",
			index,
			a.normalized,
		)
	}
	return decode_accessor(
		u32,
		doc,
		index,
		a,
		a.count,
		component_type_size(a.component),
		"index accessor",
		"indices",
		allocator,
		convert_index_values,
	)
}

// Raw JOINTS_0 components (u8/u16 VEC4) as a flat count*4 slice.
accessor_joints :: proc(
	doc: ^Doc,
	index: int,
	allocator := context.allocator,
) -> (
	values: []u32,
	count: int,
	err: asset.Error,
) {
	a := accessor_open(doc, index) or_return
	if a.type == .Mat4 {
		return nil, 0, matrix_accessor_error()
	}
	if accessor_components(a) != 4 {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: has %d components per element, must be 4 (VEC4)",
			index,
			accessor_components(a),
		)
	}
	switch a.component {
	case .U8, .U16:
	case .I8, .I16, .I32, .U32, .F32:
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: componentType %d is not one of 5121, 5123",
			index,
			int(a.component),
		)
	}
	if a.normalized {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"joint accessor %d: normalized is %v, must be false for joints",
			index,
			a.normalized,
		)
	}

	comps := accessor_components(a)
	packed := component_type_size(a.component) * comps
	values, err = decode_accessor(
		u32,
		doc,
		index,
		a,
		a.count * comps,
		packed,
		"joint accessor",
		"elements",
		allocator,
		convert_joint_values,
	)
	if err != .None {
		return nil, 0, err
	}
	return values, a.count, .None
}

// MAT4 instance matrices (inverseBindMatrices).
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
	type_value, has_type := accessor["type"]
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

	a := accessor_open(doc, index) or_return
	if a.unbacked {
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

	buffer := a.data
	if a.offset < 0 {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: byte offset %d must not be negative",
			index,
			a.offset,
		)
	}

	end := u64(a.offset) + u64(count_value - 1) * u64(a.stride) + 64
	if end > u64(len(buffer)) {
		return nil, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"matrix accessor %d: %d matrices, stride %d, from offset %d end at byte %d of a buffer of %d bytes",
			index,
			count_value,
			a.stride,
			a.offset,
			end,
			len(buffer),
		)
	}

	values = make([]vmath.Mat4, count_value, allocator)
	for element in 0 ..< count_value {
		base := a.offset + element * a.stride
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

// Shared buffer-bounds pre-check for the accessor decoders: negative offset
// or an end past the buffer is malformed. A count of zero underflows to a huge
// end and is rejected too.
@(private = "file")
accessor_in_bounds :: proc(buffer: []byte, offset, count, stride, packed: int) -> bool {
	if offset < 0 || count < 1 || offset > len(buffer) || packed > len(buffer) - offset {
		return false
	}
	// Divide: (count - 1) * stride can wrap.
	return stride <= 0 || count - 1 <= (len(buffer) - offset - packed) / stride
}

accessor_optional :: proc(
	doc: ^Doc,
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
	index := int_field(attributes, name, -1) or_return
	if index < 0 {
		return nil, false, .None
	}

	vals, _, comps, acc_err := accessor_f32(doc, index, raw_integers, allocator)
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
