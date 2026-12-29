package gltf

// Scoped glTF subset: .glb/.gltf static geometry (single material) into the
// existing mesh.Mesh + material.Loaded types. Anything outside the subset is
// a typed assets.Asset_Error, never a partial mesh.

import "base:runtime"
import "core:encoding/json"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import "src:asset"
import "src:logs"

@(private)
Buffer_Data :: struct {
	data:  []byte,
	owned: bool,
}

@(private)
Doc :: struct {
	arena:             vmem.Arena,
	root:              json.Object,
	buffers:           [dynamic]Buffer_Data,
	// bufferView index to the `buffers` entry holding its decompressed bytes.
	decoded_views:     map[int]int,
	// Accessor index to the `buffers` entry holding its Draco decoded elements.
	decoded_accessors: map[int]int,
	// Textures built ahead of material decoding.
	prebuilt:          []Texture_Job,
	base_directory:    string,
	allocator:         runtime.Allocator,
	is_glb:            bool,
	variant_count:     int,
}

// Number of declared material variants; a non-array "variants" warns once
// here and counts as none, so later walks read the stored count.
@(private)
count_variants :: proc(root: json.Object) -> int {
	if root_ext_value, has_root_ext := field(root, "extensions"); has_root_ext {
		if root_ext_obj, root_ext_ok := as_object(root_ext_value); root_ext_ok {
			if root_pl_value, has_root_pl := field(root_ext_obj, "KHR_materials_variants"); has_root_pl {
				if root_pl_obj, root_pl_ok := as_object(root_pl_value); root_pl_ok {
					if variants_value, has_variants := field(root_pl_obj, "variants"); has_variants {
						if variants_arr, variants_ok := as_array(variants_value); variants_ok {
							return len(variants_arr)
						}
						logs.warn(
							.Gltf,
							"KHR_materials_variants: \"variants\" is not an array, loading without material variants",
						)
					}
				}
			}
		}
	}
	return 0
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

// Where a bufferView's bytes live: its own buffer range, or the decompressed
// copy made by decode_meshopt_views.
@(private)
view_source :: proc(
	doc: ^Doc,
	view_index: int,
	view: json.Object,
) -> (
	buffer_index, byte_offset: int,
	err: asset.Error,
) {
	if decoded, found := doc.decoded_views[view_index]; found {
		return decoded, 0, .None
	}

	buffer_index = int_field(view, "buffer", -1) or_return
	if buffer_index < 0 || buffer_index >= len(doc.buffers) {
		return 0, 0, asset.fail(
			.Gltf,
			.MalformedGltf,
			"bufferView %d: buffer %d does not exist, the file has %d buffers",
			view_index,
			buffer_index,
			len(doc.buffers),
		)
	}

	offset_err: asset.Error
	byte_offset, offset_err = int_field(view, "byteOffset", 0)
	if offset_err != .None {
		logs.warn(
			.Gltf,
			"bufferView %d: byteOffset is not a whole number, 0 is used, its data may be wrong",
			view_index,
		)
	}
	return buffer_index, byte_offset, .None
}

// Whether the document declares `name` in extensionsUsed or -Required.
@(private)
declares_extension :: proc(root: json.Object, name: string) -> bool {
	for key in ([2]string{"extensionsUsed", "extensionsRequired"}) {
		value := field(root, key) or_continue
		list := as_array(value) or_continue
		for entry in list {
			if text, is_string := entry.(json.String); is_string && string(text) == name {
				return true
			}
		}
	}
	return false
}

@(private)
resolve_buffers :: proc(doc: ^Doc, bin_data: []byte) -> asset.Error {
	arr, arr_err := array_field(doc.root, "buffers")
	if arr_err != .None {
		return arr_err
	}

	doc.buffers = make([dynamic]Buffer_Data, 0, len(arr), doc_scratch_allocator(doc))
	for index in 0 ..< len(arr) {
		entry, obj_err := object_at(arr, index)
		if obj_err != .None {
			logs.debug(.Gltf, "in buffer %d of %d", index, len(arr))
			return obj_err
		}

		buffer_data: Buffer_Data
		uri_value, has_uri := field(entry, "uri")
		if !has_uri {
			if !doc.is_glb || index != 0 {
				// A meshopt fallback buffer: no bytes, only views whose
				// data lives compressed elsewhere point into it.
				if !declares_extension(doc.root, "EXT_meshopt_compression") {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"buffer %d has no uri; only buffer 0 of a GLB may omit it (is GLB: %v) without EXT_meshopt_compression",
						index,
						doc.is_glb,
					)
				}
				logs.debug(
					.Gltf,
					"buffer %d has no data, taken as a meshopt fallback buffer",
					index,
				)
				append(&doc.buffers, Buffer_Data{})
				continue
			}
			buffer_data = {
				data  = bin_data,
				owned = false,
			}
		} else {
			uri, is_string := uri_value.(json.String)
			if !is_string {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"buffer %d: uri is %s, it must be a string",
					index,
					kind_name(uri_value),
				)
			}
			if strings.has_prefix(string(uri), "data:") {
				decoded, dec_err := decode_data_uri(string(uri), doc_scratch_allocator(doc))
				if dec_err != .None {
					logs.debug(.Gltf, "in the data uri of buffer %d", index)
					return dec_err
				}
				buffer_data = {
					data  = decoded,
					owned = true,
				}
			} else {
				path, path_err := join_relative(doc, string(uri))
				if path_err != .None {
					logs.debug(.Gltf, "in the uri of buffer %d", index)
					return path_err
				}

				defer delete(path, doc.allocator)
				contents, read_err := os.read_entire_file(path, doc_scratch_allocator(doc))
				if read_err != nil {
					return asset.fail(
						.Gltf,
						.FileNotFound,
						"buffer %d: cannot read %q: %v",
						index,
						path,
						read_err,
					)
				}
				buffer_data = {
					data  = contents,
					owned = true,
				}
			}
		}

		byte_length, length_err := int_field(entry, "byteLength", -1)
		if length_err != .None {
			logs.debug(.Gltf, "in buffer %d", index)
			return length_err
		}
		if byte_length < 0 {
			logs.debug(
				.Gltf,
				"buffer %d: byteLength is missing or negative (%d), using all %d bytes",
				index,
				byte_length,
				len(buffer_data.data),
			)
		}
		if byte_length > len(buffer_data.data) {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"buffer %d: byteLength is %d bytes, but only %d bytes are there",
				index,
				byte_length,
				len(buffer_data.data),
			)
		}
		append(&doc.buffers, buffer_data)
	}
	total := 0
	for buffer in doc.buffers {
		total += len(buffer.data)
	}
	logs.debug(.Gltf, "%d buffers, %.2f MB", len(doc.buffers), f64(total) / (1 << 20))
	return .None
}
