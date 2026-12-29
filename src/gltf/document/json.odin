package document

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

// What a JSON value is, for messages.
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

float :: proc(value: json.Value) -> (f64, bool) {
	#partial switch entry in value {
	case json.Float:
		return entry, true
	}
	return 0, false
}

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

int_field :: proc(obj: json.Object, key: string, fallback: int) -> (int, asset.Error) {
	value, present := obj[key]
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

array_field :: proc(obj: json.Object, key: string) -> (json.Array, asset.Error) {
	value, present := obj[key]
	if !present {
		return {}, .None
	}

	arr, ok := (value).(json.Array)
	if !ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "field %q is %s, it must be an array", key, kind_name(value))
	}
	return arr, .None
}

object_at :: proc(arr: json.Array, index: int) -> (json.Object, asset.Error) {
	if index < 0 || index >= len(arr) {
		return {}, asset.fail(.Gltf, .MalformedGltf, "index %d is outside its array of %d entries", index, len(arr))
	}

	obj, ok := (arr[index]).(json.Object)
	if !ok {
		return {}, asset.fail(.Gltf, .MalformedGltf, "array entry %d of %d is %s, it must be an object", index, len(arr), kind_name(arr[index]))
	}
	return obj, .None
}

// Malformed glTF input in the .Gltf area.
malformed :: proc(format: string, args: ..any, loc := #caller_location) -> asset.Error {
	return asset.fail(.Gltf, .MalformedGltf, format, ..args, loc = loc)
}

// Reads a required-shape member: absent is (zero, false, none); present
// with the wrong kind is an error.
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
numbers :: proc(
	obj: json.Object,
	key: string,
	out: []f64,
	exact := true,
) -> (
	count: int,
	err: asset.Error,
) {
	value, present := obj[key]
	if !present {
		return 0, .None
	}

	arr, ok := (value).(json.Array)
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
unit_factor :: proc(
	obj: json.Object,
	key: string,
	fallback: f32,
) -> (
	value: f32,
	err: asset.Error,
) {
	number := factor_number(obj, key, f64(fallback)) or_return
	if number < 0 || number > 1 {
		logs.debug(.Gltf, "%q is %v, clamped to 0 to 1", key, number)
	}
	return clamp(f32(number), 0, 1), .None
}

// Index of name in names, or false.
name_value :: proc(names: []string, name: string) -> (int, bool) {
	index, found := slice.linear_search(names, name)
	return index, found
}

read_u16 :: proc(data: []byte, offset: int) -> u16 {
	return endian.unchecked_get_u16le(data[offset:][:2])
}

read_u32 :: proc(data: []byte, offset: int) -> u32 {
	return endian.unchecked_get_u32le(data[offset:][:4])
}

read_f32 :: proc(data: []byte, offset: int) -> f32 {
	return transmute(f32)read_u32(data, offset)
}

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

factor_number :: proc(obj: json.Object, key: string, fallback: f64) -> (f64, asset.Error) {
	value, present := obj[key]
	if !present {
		return fallback, .None
	}

	number, ok := float(value)
	if !ok {
		return 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"field %q is %s, it must be a number",
			key,
			kind_name(value),
		)
	}
	return number, .None
}
