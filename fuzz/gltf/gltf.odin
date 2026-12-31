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

	pick_bin := kind >= 6
	chunk := glb_chunk(data, size, pick_bin)
	if chunk.start < 0 {
		return LLVMFuzzerMutate(data, size, max_size)
	}

	inner_seed := seed / 10 + 1
	chunk_len := uint(chunk.end - chunk.start)
	_ = LLVMFuzzerMutate(data[chunk.start:], chunk_len, chunk_len)
	_ = inner_seed
	return size
}

glb_header_ok :: proc(data: [^]u8, size: uint) -> bool {
	if size < 12 {
		return false
	}
	return data[0] == 'g' && data[1] == 'l' && data[2] == 'T' && data[3] == 'F'
}

Glb_Chunk :: struct {
	start, end: int,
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
			return {-1, -1}
		}

		is_bin := typ == 0x004E4942
		if is_bin == bin {
			return {start, start + length}
		}
		pos = start + length + ((4 - length % 4) % 4)
	}
	return {-1, -1}
}
