package gltf_fuzz

import common "../common"
import "base:runtime"
import "src:gltf"
import meshes "src:mesh"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	camera: gltf.Authored_Camera
	lights: [dynamic]gltf.Light
	variants: [dynamic]string
	submeshes, err := gltf.parse(
		data,
		common.temp_dir(),
		context.allocator,
		&camera,
		&lights,
		&variants,
	)
	for name in variants {
		delete(name)
	}

	delete(variants)
	delete(lights)
	if err != .None {
		return
	}

	defer gltf.destroy(&submeshes)
	times := [4]f32{-1, 0, 0.37, 1e9}
	for &sub in submeshes {
		for index in sub.mesh.indices {
			common.require(int(index) < len(sub.mesh.positions), "index out of range")
		}

		chunks := meshes.make_chunks(&sub.mesh, 128)
		common.require(meshes.valid_chunks(chunks[:], len(sub.mesh.indices) / 3), "chunks invalid")
		delete(chunks)
		for anim in 0 ..< 8 {
			for t in times {
				gltf.apply_animation(&sub, t, anim)
			}
		}
	}
}

foreign _ {
	LLVMFuzzerMutate :: proc(data: [^]u8, size, max_size: uint) -> uint ---
}

// Mutates one GLB chunk and repairs the framing: the chunk may change length,
// its tail moves with it, and the chunk and total lengths are rewritten. The
// JSON padding is rewritten as spaces and the BIN padding as zeros, which the
// rest of the file can rely on afterwards.
@(export, link_name = "LLVMFuzzerCustomMutator")
custom_mutator :: proc "c" (
	data: [^]u8,
	size, max_size, seed: uint,
	mutations: proc "c" (data: [^]u8, size, max_size, seed: uint) -> uint,
) -> uint {
	context = runtime.default_context()
	_ = mutations
	kind := seed % 10
	if kind >= 9 || size < 20 || !glb_header_ok(data, size) {
		return LLVMFuzzerMutate(data, size, max_size)
	}

	chunk := glb_chunk(data, size, kind >= 6)
	if chunk.start < 0 || chunk.end <= chunk.start {
		return LLVMFuzzerMutate(data, size, max_size)
	}

	content := chunk.end - chunk.start
	if chunk.is_json {
		// Parse the padding away, or it would be stuffed with JSON braces.
		for content > 0 && data[chunk.start + content - 1] == ' ' {
			content -= 1
		}
	}

	// Mutate a scratch copy: growing the copy must not overwrite the tail
	// before it has moved.
	growth := int(max_size) - int(size)
	if growth < 0 {
		growth = 0
	}

	scratch := make([]byte, content + growth, context.temp_allocator)
	copy(scratch, data[chunk.start:chunk.start + content])
	new_len := int(LLVMFuzzerMutate(&scratch[0], uint(content), uint(content + growth)))
	old_span := chunk.end - chunk.start
	delta := new_len + pad_of(new_len) - old_span
	move_tail(data, chunk.end, delta, int(size))
	for at := chunk.start + new_len; at < chunk.start + new_len + pad_of(new_len); at += 1 {
		data[at] = ' ' if chunk.is_json else 0
	}
	for i in 0 ..< new_len {
		data[chunk.start + i] = scratch[i]
	}

	put_u32le(data, chunk.header, u32(new_len + pad_of(new_len)))
	put_u32le(data, 8, u32(int(size) + delta))
	return uint(int(size) + delta)
}

pad_of :: proc(length: int) -> int {
	return (4 - length % 4) % 4
}

move_tail :: proc(data: [^]u8, at, shift, size: int) {
	if shift > 0 {
		for i := size - 1; i >= at; i -= 1 {
			data[i + shift] = data[i]
		}
	} else {
		for i in at ..< size {
			data[i + shift] = data[i]
		}
	}
}

put_u32le :: proc(data: [^]u8, at: int, value: u32) {
	data[at] = byte(value)
	data[at + 1] = byte(value >> 8)
	data[at + 2] = byte(value >> 16)
	data[at + 3] = byte(value >> 24)
}

glb_header_ok :: proc(data: [^]u8, size: uint) -> bool {
	if size < 12 {
		return false
	}
	return data[0] == 'g' && data[1] == 'l' && data[2] == 'T' && data[3] == 'F'
}

Glb_Chunk :: struct {
	start, end, header: int,
	is_json:            bool,
}

glb_chunk :: proc(data: [^]u8, size: uint, bin: bool) -> Glb_Chunk {
	pos := 12
	for pos + 8 <= int(size) {
		length := int(
			u32(data[pos]) |
			u32(data[pos + 1]) << 8 |
			u32(data[pos + 2]) << 16 |
			u32(data[pos + 3]) << 24,
		)
		typ :=
			u32(data[pos + 4]) |
			u32(data[pos + 5]) << 8 |
			u32(data[pos + 6]) << 16 |
			u32(data[pos + 7]) << 24

		start := pos + 8
		if length < 0 || start + length > int(size) {
			return {-1, -1, -1, false}
		}

		is_bin := typ == 0x004E4942
		if is_bin == bin {
			return {start, start + length, pos, typ == 0x004E4F534A}
		}
		pos = start + length + ((4 - length % 4) % 4)
	}
	return {-1, -1, -1, false}
}
