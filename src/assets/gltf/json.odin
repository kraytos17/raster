package gltf

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/endian"
import json "core:encoding/json"
import "core:path/filepath"
import "core:strings"
import "src:assets"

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
int_field :: proc(obj: json.Object, key: string, fallback: int) -> (int, assets.Asset_Error) {
	value, present := field(obj, key)
	if !present {
		return fallback, .None
	}

	parsed, ok := gltf_int(value)
	if !ok {
		return 0, .MalformedGltf
	}
	return parsed, .None
}

@(private)
array_field :: proc(obj: json.Object, key: string) -> (json.Array, assets.Asset_Error) {
	value, present := field(obj, key)
	if !present {
		return {}, .None
	}

	arr, ok := as_array(value)
	if !ok {
		return {}, .MalformedGltf
	}
	return arr, .None
}

@(private)
object_at :: proc(arr: json.Array, index: int) -> (json.Object, assets.Asset_Error) {
	if index < 0 || index >= len(arr) {
		return {}, .MalformedGltf
	}

	obj, ok := as_object(arr[index])
	if !ok {
		return {}, .MalformedGltf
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
	assets.Asset_Error,
) {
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

@(private)
join_relative :: proc(doc: ^Doc, relative: string) -> (path: string, err: assets.Asset_Error) {
	if strings.contains(relative, "://") || strings.has_prefix(relative, "/") {
		return "", .UnsupportedGltf
	}

	joined, join_err := filepath.join({doc.base_directory, relative}, doc.allocator)
	if join_err != nil {
		return "", .AllocationFailed
	}
	return joined, .None
}
