#+build linux, darwin, netbsd, openbsd, freebsd
package kitty

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import srgb "src:color"
import "src:term/escape"

// A new object only this user can read and write.
@(private = "file")
shm_create :: proc(name: cstring) -> posix.FD {
	when ODIN_OS == .Darwin {
		// Darwin declares the mode as a C variadic argument.
		return posix.shm_open(name, {.CREAT, .EXCL, .RDWR}, i32(0o600))
	} else {
		return posix.shm_open(name, {.CREAT, .EXCL, .RDWR}, {.IRUSR, .IWUSR})
	}
}

shm_name :: proc(buffer: []u8, sequence: u64) -> cstring {
	name := fmt.bprintf(buffer[:len(buffer) - 1], "/raster-%d-%d", posix.getpid(), sequence)
	buffer[len(name)] = 0
	return cstring(raw_data(buffer))
}

// Creates the object `name` holding `colors` (0xAARRGGBB) as packed RGB24.
shm_write :: proc(name: cstring, colors: []u32) -> bool {
	fd := shm_create(name)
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
	for pixel, i in colors {
		rgb := srgb.unpack_rgb8(pixel)
		pixels[i * 3] = rgb[0]
		pixels[i * 3 + 1] = rgb[1]
		pixels[i * 3 + 2] = rgb[2]
	}
	return true
}

// Publishes the framebuffer as image id 1 and places it. Returns false, with
// `builder` untouched, when shared memory is unavailable.
shm_encode_frame :: proc(
	builder: ^strings.Builder,
	shm: ^Shm,
	colors: []u32,
	px_w, px_h: int,
	place: escape.Rect,
) -> bool {
	shm.sequence += 1
	buffer: [64]u8
	name := shm_name(buffer[:], shm.sequence)
	if !shm_write(name, colors) {
		return false
	}

	slot := &shm.pending[shm.sequence % SHM_RING]
	if slot^ != 0 {
		old: [64]u8
		posix.shm_unlink(shm_name(old[:], slot^))
	}

	slot^ = shm.sequence
	control := fmt.tprintf(
		"a=T,f=24,t=s,i=1,q=2,s=%d,v=%d,c=%d,r=%d",
		px_w,
		px_h,
		place.w,
		place.h,
	)

	escape.move_cursor(builder, place.x, place.y)
	shm_command(builder, control, name)
	return true
}

shm_remove :: proc(name: cstring) {
	posix.shm_unlink(name)
}

shm_destroy :: proc(shm: ^Shm) {
	for sequence in shm.pending {
		if sequence != 0 {
			buffer: [64]u8
			posix.shm_unlink(shm_name(buffer[:], sequence))
		}
	}
	shm.pending = {}
}
