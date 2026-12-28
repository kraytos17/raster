package gltf

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:encoding/json"
import "core:path/filepath"
import "core:strings"
import "src:asset"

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
	case json.Integer:
		return f64(entry), true
	case json.Float:
		return entry, true
	}
	return 0, false
}

@(private)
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
decode_data_uri :: proc(
	uri: string,
	allocator: runtime.Allocator,
) -> (
	[]byte,
	asset.Error,
) {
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
