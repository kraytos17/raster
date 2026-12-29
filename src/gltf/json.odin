package gltf

import "base:intrinsics"
import "base:runtime"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:encoding/json"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "src:asset"
import "src:logs"

@(private)
field :: proc(obj: json.Object, key: string) -> (json.Value, bool) {
	value, ok := obj[key]
	return value, ok
}

@(private)
as_object :: proc(value: json.Value) -> (json.Object, bool) {
	#partial switch entry in value {
	case json.Object:
		return entry, true
	}
	return {}, false
}

@(private)
as_array :: proc(value: json.Value) -> (json.Array, bool) {
	#partial switch entry in value {
	case json.Array:
		return entry, true
	}
	return {}, false
}
// What a JSON value is, for messages.
@(private)
kind_name :: proc(value: json.Value) -> string {
	switch _ in value {
	case json.Null:
		return "null"
	case json.Integer, json.Float:
		return "a number"
	case json.Boolean:
		return "a boolean"
	case json.String:
		return "a string"
	case json.Array:
		return "an array"
	case json.Object:
		return "an object"
	}
	return "nothing"
}

@(private)
float :: proc(value: json.Value) -> (f64, bool) {
	#partial switch entry in value {
	case json.Float:
		return entry, true
	}
	return 0, false
}

@(private)
gltf_int :: proc(value: json.Value) -> (int, bool) {
	#partial switch entry in value {
	case json.Float:
		rounded := int(entry)
		if f64(rounded) == entry && entry >= -2147483648 && entry <= 4294967295 {
			return rounded, true
		}
	}
	return 0, false
}

@(private)
int_field :: proc(obj: json.Object, key: string, fallback: int) -> (int, asset.Error) {
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	parsed, ok := gltf_int(value)
	if !ok {
		return 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"field %q is %s (numeric value %v), allowed is a whole number from -2147483648 to 4294967295",
			key,
			kind_name(value),
			float(value) or_else 0,
		)
	}
	return parsed, .None
}

@(private)
array_field :: proc(obj: json.Object, key: string) -> (json.Array, asset.Error) {
	value, present := field(obj, key)
	if !present {
		return {}, .None
	}

	arr, ok := as_array(value)
	if !ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "field %q is %s, it must be an array", key, kind_name(value))
	}
	return arr, .None
}

@(private)
object_at :: proc(arr: json.Array, index: int) -> (json.Object, asset.Error) {
	if index < 0 || index >= len(arr) {
		return {}, asset.fail(.Gltf, .MalformedGltf, "index %d is outside its array of %d entries", index, len(arr))
	}

	obj, ok := as_object(arr[index])
	if !ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "array entry %d of %d is %s, it must be an object", index, len(arr), kind_name(arr[index]))
	}
	return obj, .None
}

// Malformed glTF input in the .Gltf area.
@(private)
malformed :: proc(format: string, args: ..any, loc := #caller_location) -> asset.Error {
	return asset.fail(.Gltf, .MalformedGltf, format, ..args, loc = loc)
}

// Reads a required-shape member: absent is (zero, false, none); present
// with the wrong kind is an error.
@(private)
member :: proc(
	obj: json.Object,
	key: string,
	$T: typeid,
) -> (
	value: T,
	present: bool,
	err: asset.Error,
) where intrinsics.type_is_variant_of(json.Value, T) {
	raw, ok := obj[key]
	if !ok {
		return {}, false, .None
	}

	typed, is_typed := raw.(T)
	if !is_typed {
		return {}, true, malformed("field %q is %s, it must be another kind of value", key, kind_name(raw))
	}
	return typed, true, .None
}

// Reads len(out) numbers (or at most that many) into out. Absent leaves
// out untouched and counts 0; present fills the leading entries.
@(private)
numbers :: proc(
	obj: json.Object,
	key: string,
	out: []f64,
	exact := true,
) -> (
	count: int,
	err: asset.Error,
) {
	value, present := field(obj, key)
	if !present {
		return 0, .None
	}

	arr, ok := as_array(value)
	if !ok || (exact && len(arr) != len(out)) || (!exact && len(arr) > len(out)) {
		return 0, malformed(
			"%q must be an array of %d numbers (is an array: %v, entries: %d)",
			key,
			len(out),
			ok,
			len(arr),
		)
	}
	for entry, index in arr {
		number, num_ok := float(entry)
		if !num_ok {
			return 0, malformed("%q: entry %d is %v, must be a number", key, index, arr[index])
		}
		out[index] = number
	}
	return len(arr), .None
}

// A factor clamped to 0..1, with a debug note when clamped.
@(private)
unit_factor :: proc(obj: json.Object, key: string, fallback: f32) -> (f32, asset.Error) {
	number, num_err := factor_number(obj, key, f64(fallback))
	if num_err != .None {
		return 0, num_err
	}
	if number < 0 || number > 1 {
		logs.debug(.Gltf, "%q is %v, clamped to 0 to 1", key, number)
	}
	return clamp(f32(number), 0, 1), .None
}

// Index of name in names, or false.
@(private)
name_value :: proc(names: []string, name: string) -> (int, bool) {
	index, found := slice.linear_search(names, name)
	return index, found
}

@(private)
read_u16 :: proc(data: []byte, offset: int) -> u16 {
	return endian.unchecked_get_u16le(data[offset:][:2])
}

@(private)
read_u32 :: proc(data: []byte, offset: int) -> u32 {
	return endian.unchecked_get_u32le(data[offset:][:4])
}

@(private)
read_f32 :: proc(data: []byte, offset: int) -> f32 {
	return transmute(f32)read_u32(data, offset)
}

@(private)
decode_data_uri :: proc(uri: string, allocator: runtime.Allocator) -> ([]byte, asset.Error) {
	comma := strings.index_byte(uri, ',')
	if comma < 0 {
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"data uri of %d characters starting %q has no comma before its data",
			len(uri),
			uri[:min(len(uri), 32)],
		)
	}

	decoded, err := base64.decode(uri[comma + 1:], allocator = allocator)
	if err != nil {
		if _, is_alloc := err.(runtime.Allocator_Error); is_alloc {
			return nil, asset.fail(
				.Gltf,
				.AllocationFailed,
				"no memory to decode a data uri of %d characters: %v",
				len(uri),
				err,
			)
		}
		return nil, asset.fail(
			.Gltf,
			.MalformedGltf,
			"data uri starting %q: %d characters of base64 do not decode: %v",
			uri[:min(comma, 32)],
			len(uri) - comma - 1,
			err,
		)
	}
	return decoded, .None
}

@(private)
join_relative :: proc(doc: ^Doc, relative: string) -> (path: string, err: asset.Error) {
	if strings.contains(relative, "://") || strings.has_prefix(relative, "/") {
		return "", asset.fail(
			.Gltf,
			.UnsupportedGltf,
			"uri %q is absolute or has a scheme, only paths relative to the model are allowed",
			relative,
		)
	}

	joined, join_err := filepath.join({doc.base_directory, relative}, doc.allocator)
	if join_err != nil {
		return "", asset.fail(
			.Gltf,
			.AllocationFailed,
			"cannot join folder %q and uri %q: %v",
			doc.base_directory,
			relative,
			join_err,
		)
	}
	return joined, .None
}
