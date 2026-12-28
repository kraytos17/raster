package gltf

// Decoder for the EXT_meshopt_compression bitstreams and filters:
// https://github.com/KhronosGroup/glTF/tree/main/extensions/2.0/Vendor/EXT_meshopt_compression

import "core:encoding/json"
import "core:math"
import "core:time"
import "src:asset"
import "src:logs"

@(private)
Meshopt_Mode :: enum {
	Attributes,
	Triangles,
	Indices,
}

@(private)
Meshopt_Filter :: enum {
	None,
	Octahedral,
	Quaternion,
	Exponential,
}

// Decodes `src` into `dst`, which holds exactly count*stride bytes. Returns
// false on any malformed input. Does not allocate.
@(private)
meshopt_decode :: proc(
	dst, src: []byte,
	count, stride: int,
	mode: Meshopt_Mode,
	filter: Meshopt_Filter,
) -> bool {
	if count < 0 || stride <= 0 || len(dst) != count * stride {
		return false
	}
	switch filter {
	case .None:
	case .Octahedral:
		if mode != .Attributes || (stride != 4 && stride != 8) {
			return false
		}
	case .Quaternion:
		if mode != .Attributes || stride != 8 {
			return false
		}
	case .Exponential:
		if mode != .Attributes || stride % 4 != 0 {
			return false
		}
	}
	switch mode {
	case .Attributes:
		if !decode_attributes(dst, src, count, stride) {
			return false
		}
	case .Triangles:
		return decode_triangles(dst, src, count, stride)
	case .Indices:
		return decode_indices(dst, src, count, stride)
	}
	switch filter {
	case .None:
	case .Octahedral:
		filter_octahedral(dst, stride)
	case .Quaternion:
		filter_quaternion(dst)
	case .Exponential:
		filter_exponential(dst)
	}
	return true
}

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
		mode: Meshopt_Mode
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

		filter := Meshopt_Filter.None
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
		if !meshopt_decode(decoded, packed, count, stride, mode, filter) {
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

@(private = "file")
MAX_BLOCK_ELEMENTS :: 256

@(private = "file")
decode_attributes :: proc(dst, src: []byte, count, stride: int) -> bool {
	if stride > 256 || stride % 4 != 0 {
		return false
	}

	tail := max(32, stride)
	if len(src) < 1 + tail || src[0] != 0xa0 {
		return false
	}

	data := src[1:len(src) - tail]
	// The previous element, starting from the baseline in the tail block.
	last: [256]byte
	copy(last[:stride], src[len(src) - stride:])
	max_block := min((8192 / stride) &~ 15, MAX_BLOCK_ELEMENTS)
	pos := 0
	deltas: [MAX_BLOCK_ELEMENTS]byte
	for first := 0; first < count; first += max_block {
		elements := min(count - first, max_block)
		groups := (elements + 15) / 16
		header_size := (groups + 3) / 4
		for k in 0 ..< stride {
			if pos + header_size > len(data) {
				return false
			}

			header := data[pos:pos + header_size]
			pos += header_size
			for group in 0 ..< groups {
				bits := (header[group / 4] >> uint((group % 4) * 2)) & 3
				if !decode_group(deltas[group * 16:][:16], data, &pos, bits) {
					return false
				}
			}

			value := last[k]
			for i in 0 ..< elements {
				delta := deltas[i]
				value += (delta >> 1) ~ (0 - (delta & 1))
				dst[(first + i) * stride + k] = value
			}
			last[k] = value
		}
	}
	return pos == len(data)
}

// One group of 16 zigzag deltas: all zero, 2-bit or 4-bit values with a
// sentinel escaping to literal bytes, or 16 literal bytes.
@(private = "file")
decode_group :: proc(out, data: []byte, pos: ^int, mode: byte) -> bool {
	switch mode {
	case 0:
		for &value in out {
			value = 0
		}
	case 1, 2:
		width := 2 if mode == 1 else 4
		per_byte := 8 / width
		packed_size := 16 / per_byte
		if pos^ + packed_size > len(data) {
			return false
		}

		packed := data[pos^:pos^ + packed_size]
		pos^ += packed_size
		sentinel := byte((1 << uint(width)) - 1)
		for &value, i in out {
			shift := uint(8 - width * (i % per_byte + 1))
			value = (packed[i / per_byte] >> shift) & sentinel
			if value == sentinel {
				if pos^ >= len(data) {
					return false
				}
				value = data[pos^]
				pos^ += 1
			}
		}
	case:
		if pos^ + 16 > len(data) {
			return false
		}

		copy(out, data[pos^:pos^ + 16])
		pos^ += 16
	}
	return true
}

@(private = "file")
read_varint :: proc(data: []byte, pos: ^int) -> (value: u32, ok: bool) {
	for i in 0 ..< 5 {
		if pos^ >= len(data) {
			return 0, false
		}

		b := data[pos^]
		pos^ += 1
		value |= u32(b & 0x7f) << uint(i * 7)
		if b < 0x80 {
			break
		}
	}
	return value, true
}

@(private = "file")
unzigzag :: #force_inline proc(v: u32) -> u32 {
	return (v >> 1) ~ (0 - (v & 1))
}

@(private = "file")
write_index :: #force_inline proc(dst: []byte, i, stride: int, value: u32) {
	at := i * stride
	dst[at] = byte(value)
	dst[at + 1] = byte(value >> 8)
	if stride == 4 {
		dst[at + 2] = byte(value >> 16)
		dst[at + 3] = byte(value >> 24)
	}
}

@(private = "file")
Triangle_Fifos :: struct {
	edges:     [16][2]u32,
	vertices:  [16]u32,
	edge_at:   int,
	vertex_at: int,
}

@(private = "file")
push_edge :: #force_inline proc(f: ^Triangle_Fifos, a, b: u32) {
	f.edges[f.edge_at & 15] = {a, b}
	f.edge_at += 1
}

@(private = "file")
push_vertex :: #force_inline proc(f: ^Triangle_Fifos, v: u32) {
	f.vertices[f.vertex_at & 15] = v
	f.vertex_at += 1
}

// Entry `k` back from the most recently pushed one (k = 0).
@(private = "file")
recent_vertex :: #force_inline proc(f: ^Triangle_Fifos, k: int) -> u32 {
	return f.vertices[(f.vertex_at - 1 - k) & 15]
}

@(private = "file")
decode_triangles :: proc(dst, src: []byte, count, stride: int) -> bool {
	if (stride != 2 && stride != 4) || count % 3 != 0 {
		return false
	}

	triangles := count / 3
	if len(src) < 1 + triangles + 16 || src[0] != 0xe1 {
		return false
	}

	codes := src[1:1 + triangles]
	data := src[1 + triangles:len(src) - 16]
	codeaux := src[len(src) - 16:]

	fifo: Triangle_Fifos
	for &edge in fifo.edges {
		edge = {max(u32), max(u32)}
	}
	for &vertex in fifo.vertices {
		vertex = max(u32)
	}

	next, last: u32
	pos := 0

	// An explicitly encoded index, as a delta from the previous one.
	explicit :: proc(data: []byte, pos: ^int, last: ^u32) -> (u32, bool) {
		v, ok := read_varint(data, pos)
		last^ += unzigzag(v)
		return last^, ok
	}

	for code, t in codes {
		a, b, c: u32
		ok := true
		x, y := int(code >> 4), int(code & 15)
		if x < 15 {
			// A recent edge plus one vertex.
			edge := fifo.edges[(fifo.edge_at - 1 - x) & 15]
			a, b = edge[0], edge[1]
			push := true
			switch y {
			case 0:
				c = next
				next += 1
			case 13:
				last -= 1
				c = last
			case 14:
				last += 1
				c = last
			case 15:
				c, ok = explicit(data, &pos, &last)
			case:
				c = recent_vertex(&fifo, y)
				push = false
			}

			push_edge(&fifo, c, b)
			push_edge(&fifo, a, c)
			if push {
				push_vertex(&fifo, c)
			}
		} else {
			push_b, push_c: bool
			if y < 14 {
				aux := codeaux[y]
				z, w := int(aux >> 4), int(aux & 15)
				a = next
				next += 1
				if z == 0 {
					b = next
					next += 1
				} else {
					b = recent_vertex(&fifo, z - 1)
				}
				if w == 0 {
					c = next
					next += 1
				} else {
					c = recent_vertex(&fifo, w - 1)
				}
				push_b, push_c = z == 0, w == 0
			} else {
				if pos >= len(data) {
					return false
				}

				aux := data[pos]
				pos += 1
				if aux == 0 {
					next = 0
				}

				z, w := int(aux >> 4), int(aux & 15)
				if y == 14 {
					a = next
					next += 1
				}
				if z == 0 {
					b = next
					next += 1
				} else if z < 15 {
					b = recent_vertex(&fifo, z - 1)
				}
				if w == 0 {
					c = next
					next += 1
				} else if w < 15 {
					c = recent_vertex(&fifo, w - 1)
				}

				ok_a, ok_b, ok_c := true, true, true
				if y == 15 {
					a, ok_a = explicit(data, &pos, &last)
				}
				if z == 15 {
					b, ok_b = explicit(data, &pos, &last)
				}
				if w == 15 {
					c, ok_c = explicit(data, &pos, &last)
				}

				ok = ok_a && ok_b && ok_c
				push_b, push_c = z == 0 || z == 15, w == 0 || w == 15
			}

			push_edge(&fifo, b, a)
			push_edge(&fifo, c, b)
			push_edge(&fifo, a, c)
			push_vertex(&fifo, a)
			if push_b {
				push_vertex(&fifo, b)
			}
			if push_c {
				push_vertex(&fifo, c)
			}
		}
		if !ok {
			return false
		}

		write_index(dst, t * 3, stride, a)
		write_index(dst, t * 3 + 1, stride, b)
		write_index(dst, t * 3 + 2, stride, c)
	}
	return pos == len(data)
}

@(private = "file")
decode_indices :: proc(dst, src: []byte, count, stride: int) -> bool {
	if stride != 2 && stride != 4 {
		return false
	}
	if len(src) < 1 + 4 || src[0] != 0xd1 {
		return false
	}

	data := src[1:len(src) - 4]
	last: [2]u32
	pos := 0
	for i in 0 ..< count {
		v, ok := read_varint(data, &pos)
		if !ok {
			return false
		}

		baseline := v & 1
		last[baseline] += unzigzag(v >> 1)
		write_index(dst, i, stride, last[baseline])
	}
	return pos == len(data)
}

@(private = "file")
load_i16 :: #force_inline proc(data: []byte, at: int) -> i16 {
	return i16(u16(data[at]) | u16(data[at + 1]) << 8)
}

@(private = "file")
store_i16 :: #force_inline proc(data: []byte, at: int, value: i16) {
	data[at] = byte(u16(value))
	data[at + 1] = byte(u16(value) >> 8)
}

// Octahedral unit vectors to normalized x, y, z; the fourth component is
// left as is. Components are i8 (stride 4) or i16 (stride 8).
@(private = "file")
filter_octahedral :: proc(data: []byte, stride: int) {
	wide := stride == 8
	limit: f32 = 32767 if wide else 127
	for at := 0; at < len(data); at += stride {
		input: [3]f32
		for &value, k in input {
			value = f32(load_i16(data, at + k * 2)) if wide else f32(i8(data[at + k]))
		}

		one := max(input[2], 1)
		x := input[0] / one
		y := input[1] / one
		z := 1 - abs(x) - abs(y)
		t := min(z, 0)
		x -= math.copy_sign(t, x)
		y -= math.copy_sign(t, y)
		length := math.sqrt(x * x + y * y + z * z)
		for value, k in ([3]f32{x, y, z}) {
			rounded := math.round(value / length * limit)
			if wide {
				store_i16(data, at + k * 2, i16(rounded))
			} else {
				data[at + k] = byte(i8(rounded))
			}
		}
	}
}

// Three smallest quaternion components plus the index of the largest, to
// four normalized i16 components.
@(private = "file")
filter_quaternion :: proc(data: []byte) {
	for at := 0; at < len(data); at += 8 {
		tag := load_i16(data, at + 6)
		scale := f32(1 / math.SQRT_TWO) / f32(tag | 3)
		x := f32(load_i16(data, at)) * scale
		y := f32(load_i16(data, at + 2)) * scale
		z := f32(load_i16(data, at + 4)) * scale
		w := math.sqrt(max(0, 1 - x * x - y * y - z * z))
		largest := int(tag & 3)
		for value, k in ([4]f32{w, x, y, z}) {
			store_i16(data, at + ((largest + k) % 4) * 2, i16(math.round(value * 32767)))
		}
	}
}

// 8-bit exponent and 24-bit mantissa to f32.
@(private = "file")
filter_exponential :: proc(data: []byte) {
	for at := 0; at < len(data); at += 4 {
		bits := i32(
			u32(data[at]) |
			u32(data[at + 1]) << 8 |
			u32(data[at + 2]) << 16 |
			u32(data[at + 3]) << 24,
		)

		exponent := clamp(bits >> 24, -126, 127)
		mantissa := (bits << 8) >> 8
		power := transmute(f32)(u32(exponent + 127) << 23)
		result := transmute(u32)(power * f32(mantissa))
		data[at] = byte(result)
		data[at + 1] = byte(result >> 8)
		data[at + 2] = byte(result >> 16)
		data[at + 3] = byte(result >> 24)
	}
}
