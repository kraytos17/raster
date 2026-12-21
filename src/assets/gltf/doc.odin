package gltf

import "base:runtime"
import json "core:encoding/json"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import "src:assets"

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing Mesh + assets.Loaded_Pbr_Material types. Anything outside the subset is
// a typed assets.Asset_Error, never a partial mesh.

@(private)
Buffer_Data :: struct {
	data:  []byte,
	owned: bool,
}

@(private)
Doc :: struct {
	arena:          vmem.Arena,
	root:           json.Object,
	buffers:        [dynamic]Buffer_Data,
	base_directory: string,
	allocator:      runtime.Allocator,
	is_glb:         bool,
}

// Scratch allocator for doc-internal parse allocations (buffers, sparse
// temp indices/values, image decode storage). Freed wholesale by
// doc_destroy; escaping allocations keep using doc.allocator.
@(private)
doc_scratch_allocator :: proc(doc: ^Doc) -> mem.Allocator {
	return vmem.arena_allocator(&doc.arena)
}

doc_destroy :: proc(doc: ^Doc) {
	vmem.arena_destroy(&doc.arena)
	free(doc, doc.allocator)
}

@(private)
resolve_buffers :: proc(doc: ^Doc, bin_data: []byte) -> assets.Asset_Error {
	arr, arr_err := array_field(doc.root, "buffers")
	if arr_err != .None {
		return arr_err
	}

	doc.buffers = make([dynamic]Buffer_Data, 0, len(arr), doc_scratch_allocator(doc))
	for index in 0 ..< len(arr) {
		entry, obj_err := object_at(arr, index)
		if obj_err != .None {
			return obj_err
		}

		buffer_data: Buffer_Data
		uri_value, has_uri := field(entry, "uri")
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
				decoded, dec_err := decode_data_uri(string(uri), doc_scratch_allocator(doc))
				if dec_err != .None {
					return dec_err
				}
				buffer_data = {
					data  = decoded,
					owned = true,
				}
			} else {
				path, path_err := join_relative(doc, string(uri))
				if path_err != .None {
					return path_err
				}

				defer delete(path, doc.allocator)
				contents, read_err := os.read_entire_file(path, doc_scratch_allocator(doc))
				if read_err != nil {
					return .FileNotFound
				}
				buffer_data = {
					data  = contents,
					owned = true,
				}
			}
		}

		byte_length, length_err := int_field(entry, "byteLength", -1)
		if length_err != .None {
			return length_err
		}
		if byte_length > len(buffer_data.data) {
			return .MalformedGltf
		}
		append(&doc.buffers, buffer_data)
	}
	return .None
}

