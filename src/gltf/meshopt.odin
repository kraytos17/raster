package gltf

import "core:encoding/json"
import "core:time"
import "src:asset"
import "src:gltf/meshopt"
import "src:logs"

// Decompresses every EXT_meshopt_compression bufferView into a buffer of its
// own, recorded in doc.decoded_views for view_source.
@(private)
decode_meshopt_views :: proc(doc: ^Doc) -> (err: asset.Error) {
	views_value, has_views := field(doc.root, "bufferViews")
	if !has_views {
		return .None
	}

	views, is_array := as_array(views_value)
	if !is_array {
		return asset.fail(.Gltf, .MalformedGltf, "top level \"bufferViews\" is not an array")
	}

	scratch := doc_scratch_allocator(doc)
	doc.decoded_views = make(map[int]int, scratch)
	start := time.tick_now()
	view_count, packed_bytes, decoded_bytes := 0, 0, 0
	for index in 0 ..< len(views) {
		defer if err != .None {
			logs.debug(.Gltf, "in the meshopt data of bufferView %d", index)
		}
		view := object_at(views, index) or_return
		extensions_value := field(view, "extensions") or_continue
		extensions, extensions_ok := as_object(extensions_value)
		if !extensions_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: \"extensions\" is not an object",
				index,
			)
		}

		compression_value := field(extensions, "EXT_meshopt_compression") or_continue
		compression, compression_ok := as_object(compression_value)
		if !compression_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: EXT_meshopt_compression is not an object",
				index,
			)
		}

		buffer_index := int_field(compression, "buffer", -1) or_return
		offset := int_field(compression, "byteOffset", 0) or_return
		length := int_field(compression, "byteLength", -1) or_return
		stride := int_field(compression, "byteStride", -1) or_return
		count := int_field(compression, "count", -1) or_return
		if buffer_index < 0 || buffer_index >= len(doc.buffers) || offset < 0 || length < 0 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: meshopt buffer %d must be 0 or more and below %d, byteOffset %d and byteLength %d not negative",
				index,
				buffer_index,
				len(doc.buffers),
				offset,
				length,
			)
		}

		source := doc.buffers[buffer_index].data
		if offset > len(source) || length > len(source) - offset || stride < 1 || count < 1 {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: meshopt %d bytes from offset %d must fit in %d, byteStride %d and count %d must be at least 1",
				index,
				length,
				offset,
				len(source),
				stride,
				count,
			)
		}

		mode_value, _ := field(compression, "mode")
		mode_name, _ := mode_value.(json.String)
		mode: meshopt.Mode
		switch string(mode_name) {
		case "ATTRIBUTES":
			mode = .Attributes
		case "TRIANGLES":
			mode = .Triangles
		case "INDICES":
			mode = .Indices
		case:
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: meshopt mode %q is not one of ATTRIBUTES, TRIANGLES, INDICES",
				index,
				mode_name,
			)
		}

		filter := meshopt.Filter.None
		if filter_value, has_filter := field(compression, "filter"); has_filter {
			filter_name, _ := filter_value.(json.String)
			switch string(filter_name) {
			case "NONE":
			case "OCTAHEDRAL":
				filter = .Octahedral
			case "QUATERNION":
				filter = .Quaternion
			case "EXPONENTIAL":
				filter = .Exponential
			case:
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"bufferView %d: meshopt filter %q is not one of NONE, OCTAHEDRAL, QUATERNION, EXPONENTIAL",
					index,
					filter_name,
				)
			}
		}

		MAX_DECODED :: 1 << 29
		if stride > MAX_DECODED || count > MAX_DECODED / stride {
			return asset.fail(
				.Gltf,
				.UnsupportedGltf,
				"bufferView %d: meshopt data of %d elements of %d bytes is above the limit of %d bytes",
				index,
				count,
				stride,
				MAX_DECODED,
			)
		}

		size := count * stride
		view_length := int_field(view, "byteLength", -1) or_return
		view_stride := int_field(view, "byteStride", stride) or_return
		if view_length != size || view_stride != stride {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: byteLength %d and byteStride %d must match the meshopt data, %d and %d bytes",
				index,
				view_length,
				view_stride,
				size,
				stride,
			)
		}

		decoded := make([]byte, size, scratch)
		packed := source[offset:offset + length]
		if !meshopt.Decode(decoded, packed, count, stride, mode, filter) {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"bufferView %d: meshopt could not decode %d bytes to %d elements of %d bytes (mode %v, filter %v)",
				index,
				length,
				count,
				stride,
				mode,
				filter,
			)
		}

		doc.decoded_views[index] = len(doc.buffers)
		append(&doc.buffers, Buffer_Data{data = decoded, owned = true})
		view_count += 1
		packed_bytes += length
		decoded_bytes += size
	}
	if view_count > 0 {
		logs.debug(
			.Gltf,
			"decoded %d meshopt bufferViews, %.2f MB to %.2f MB, in %.1f ms",
			view_count,
			f64(packed_bytes) / (1 << 20),
			f64(decoded_bytes) / (1 << 20),
			time.duration_milliseconds(time.tick_since(start)),
		)
	}
	return .None
}
