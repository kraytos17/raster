package presenter

import base64 "core:encoding/base64"
import "core:fmt"
import "core:strings"
import posix "core:sys/posix"

// Kitty graphics over POSIX shared memory (t=s): raw RGB24 is written to a
// named object and only its name crosses the pty. The terminal unlinks the
// objects it consumes; the ring below reclaims any it did not.

@(private = "file")
SHM_RING :: 8

Kitty_Shm :: struct {
	sequence: u64,
	pending:  [SHM_RING]u64, // sequence numbers still possibly linked, 0 = none
}

kitty_shm_name :: proc(buffer: []u8, sequence: u64) -> cstring {
	name := fmt.bprintf(buffer[:len(buffer) - 1], "/raster-%d-%d", posix.getpid(), sequence)
	buffer[len(name)] = 0
	return cstring(raw_data(buffer))
}

// Creates the object `name` holding `colors` (0xAARRGGBB) as packed RGB24.
kitty_shm_write :: proc(name: cstring, colors: []u32) -> bool {
	fd := posix.shm_open(name, {.CREAT, .EXCL, .RDWR}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return false
	}

	defer posix.close(fd)
	size := len(colors) * 3
	if posix.ftruncate(fd, posix.off_t(size)) != .OK {
		posix.shm_unlink(name)
		return false
	}

	mapped := posix.mmap(nil, uint(size), {.READ, .WRITE}, {.SHARED}, fd)
	if mapped == posix.MAP_FAILED {
		posix.shm_unlink(name)
		return false
	}

	defer posix.munmap(mapped, uint(size))
	pixels := ([^]u8)(mapped)
	for color, i in colors {
		pixels[i * 3] = u8(color >> 16)
		pixels[i * 3 + 1] = u8(color >> 8)
		pixels[i * 3 + 2] = u8(color)
	}
	return true
}

// Escape sequence that names a shared-memory object in a graphics command.
kitty_shm_command :: proc(builder: ^strings.Builder, control: string, name: cstring) -> bool {
	encoded, err := base64.encode(
		transmute([]byte)string(name),
		allocator = context.temp_allocator,
	)
	if err != nil {
		return false
	}

	strings.write_string(builder, "\x1b_G")
	strings.write_string(builder, control)
	strings.write_byte(builder, ';')
	strings.write_string(builder, encoded)
	strings.write_string(builder, "\x1b\\")
	return true
}

// Publishes the framebuffer as image id 1 and places it. Returns false, with
// `builder` untouched, when shared memory is unavailable.
kitty_shm_encode_frame :: proc(
	builder: ^strings.Builder,
	shm: ^Kitty_Shm,
	colors: []u32,
	px_w, px_h: int,
	used_cols, used_rows: int,
	origin_col, origin_row: int,
) -> bool {
	shm.sequence += 1
	buffer: [64]u8
	name := kitty_shm_name(buffer[:], shm.sequence)
	if !kitty_shm_write(name, colors) {
		return false
	}

	slot := &shm.pending[shm.sequence % SHM_RING]
	if slot^ != 0 {
		old: [64]u8
		posix.shm_unlink(kitty_shm_name(old[:], slot^))
	}

	slot^ = shm.sequence
	control := fmt.tprintf(
		"a=T,f=24,t=s,i=1,q=2,s=%d,v=%d,c=%d,r=%d",
		px_w,
		px_h,
		used_cols,
		used_rows,
	)

	start := strings.builder_len(builder^)
	fmt.sbprintf(builder, "\x1b[%d;%dH", origin_row + 1, origin_col + 1)
	if !kitty_shm_command(builder, control, name) {
		resize(&builder.buf, start)
		return false
	}
	return true
}

kitty_shm_destroy :: proc(shm: ^Kitty_Shm) {
	for sequence in shm.pending {
		if sequence != 0 {
			buffer: [64]u8
			posix.shm_unlink(kitty_shm_name(buffer[:], sequence))
		}
	}
	shm.pending = {}
}
