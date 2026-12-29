#+build linux
package kitty

import "core:encoding/base64"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "src:term/escape"

// The bytes of shared-memory object `name`, or ok = false if it does not exist.
@(private = "file")
read_object :: proc(name: cstring, size: int) -> (bytes: []u8, ok: bool) {
	fd := posix.shm_open(name, {}, {})
	if fd < 0 {
		return nil, false
	}
	defer posix.close(fd)

	mapped := posix.mmap(nil, uint(size), {.READ}, {.SHARED}, fd)
	if mapped == posix.MAP_FAILED {
		return nil, false
	}
	defer posix.munmap(mapped, uint(size))
	return slice.clone(([^]u8)(mapped)[:size], context.temp_allocator), true
}

// One test, so that no two tests share the process's object names.
@(test)
test_shm_frames_hold_rgb_and_are_reclaimed :: proc(t: ^testing.T) {
	shm: Shm
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	defer shm_destroy(&shm)

	pixels := []u32{0xFF11_2233, 0x0044_5566}
	ok := shm_encode_frame(&builder, &shm, pixels, 2, 1, escape.Rect{x = 5, y = 6, w = 4, h = 3})
	testing.expect(t, ok, "shared memory available")

	buffer: [64]u8
	first := shm_name(buffer[:], 1)
	bytes, found := read_object(first, 6)
	testing.expect(t, found, "object created")
	testing.expect(t, slice.equal(bytes, []u8{0x11, 0x22, 0x33, 0x44, 0x55, 0x66}), "RGB24")

	out := strings.to_string(builder)
	head := "\x1b[7;6H\x1b_Ga=T,f=24,t=s,i=1,q=2,s=2,v=1,c=4,r=3;"
	testing.expectf(t, strings.has_prefix(out, head), "got %q", out)
	payload := out[len(head):len(out) - 2]
	decoded, err := base64.decode(payload, allocator = context.temp_allocator)
	testing.expect(t, err == nil, "payload is base64")
	testing.expect_value(t, string(decoded), string(first))

	// A terminal that never consumes them leaves only the latest few linked.
	for _ in 0 ..< SHM_RING {
		testing.expect(t, shm_encode_frame(&builder, &shm, pixels, 2, 1, escape.Rect{x = 0, y = 0, w = 4, h = 3}), "frame")
	}
	_, found = read_object(first, 6)
	testing.expect(t, !found, "the oldest object is unlinked")
	second_buffer: [64]u8
	second := shm_name(second_buffer[:], 2)
	_, found = read_object(second, 6)
	testing.expect(t, found, "a recent object is still there")

	shm_destroy(&shm)
	_, found = read_object(second, 6)
	testing.expect(t, !found, "destroy unlinks the rest")
}
