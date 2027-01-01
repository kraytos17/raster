package common

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"

// A heap allocator that fills fresh blocks with 0xCD and freed blocks with
// 0xAB, so stale reads and uninitialised ones surface as faults or failed
// checks instead of passing silently. AddressSanitizer already quarantines
// freed blocks; this also covers the non-ASan replay build.
poison_backing: mem.Allocator

poison_alloc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location: runtime.Source_Code_Location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	if mode == .Free && old_memory != nil {
		mem.set(old_memory, 0xAB, old_size)
	}
	memory, err := poison_backing.procedure(
		poison_backing.data,
		mode,
		size,
		alignment,
		old_memory,
		old_size,
		location,
	)
	if mode == .Alloc && err == .None {
		mem.set(&memory[0], 0xCD, size)
	}
	return memory, err
}

// The fuzzer calls these through the two exports each target declares.
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	context = runtime.default_context()
	poison_backing = context.allocator
	context.allocator = mem.Allocator {
		data      = nil,
		procedure = poison_alloc,
	}

	runtime._startup_runtime()
	return 0
}

test_one :: proc "c" (data: [^]u8, size: uint, run: proc(_: []byte)) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	run(data[:size])
	return 0
}

require :: proc(ok: bool, what: string) {
	if !ok {
		fmt.eprintfln("fuzz: %s", what)
		intrinsics.trap()
	}
}

// An empty directory tree on shared memory, deep enough for `../` fixtures.
temp_dir :: proc() -> string {
	dir := fmt.tprintf("/dev/shm/raster-fuzz/%d/a/b/c/d", os.get_pid())
	if !os.is_dir(dir) {
		os.make_directory_all(dir)
	}
	return dir
}

// Carves values out of the input in order; zeros once it runs out.
Reader :: struct {
	data: []byte,
	pos:  int,
}

reader :: proc(data: []byte) -> Reader {
	return {data = data}
}

next_byte :: proc(r: ^Reader) -> byte {
	if r.pos >= len(r.data) {
		return 0
	}

	b := r.data[r.pos]
	r.pos += 1
	return b
}

u8_value :: proc(r: ^Reader) -> u8 {
	return u8(next_byte(r))
}

bool_value :: proc(r: ^Reader) -> bool {
	return next_byte(r) & 1 == 1
}

// An unsigned integer of `bytes` bytes, little endian.
uint_value :: proc(r: ^Reader, bytes: int) -> uint {
	value: uint
	for i in 0 ..< bytes {
		value |= uint(next_byte(r)) << uint(8 * i)
	}
	return value
}

int_value :: proc(r: ^Reader, lo, hi: int) -> int {
	span := hi - lo + 1
	if span <= 0 {
		return lo
	}
	return lo + int(uint_value(r, 4) % uint(span))
}

f32_value :: proc(r: ^Reader, lo, hi: f32) -> f32 {
	unit := f32(uint_value(r, 4)) / f32(max(u32))
	return lo + unit * (hi - lo)
}

f32_bits :: proc(r: ^Reader) -> f32 {
	return transmute(f32)u32(uint_value(r, 4))
}

enum_value :: proc(r: ^Reader, $E: typeid) -> E {
	return $E(int_value(r, 0, int(len($E)) - 1))
}

slice_value :: proc(r: ^Reader, data: []byte, max_len: int) -> []byte {
	if len(data) == 0 || max_len <= 0 {
		return {}
	}

	start := int(uint_value(r, 2) % uint(len(data)))
	length := int(uint_value(r, 2) % uint(min(max_len, len(data) - start)))
	return data[start:start + length]
}

rest :: proc(r: ^Reader) -> []byte {
	if r.pos >= len(r.data) {
		return {}
	}

	out := r.data[r.pos:]
	r.pos = len(r.data)
	return out
}
