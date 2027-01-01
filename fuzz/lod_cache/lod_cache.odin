package lod_cache

import common "../common"
import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:sys/linux"
import "src:lod"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	if len(data) < 16 {
		return
	}

	dir := common.temp_dir()
	content := make([]byte, len(data))
	defer delete(content)

	copy(content, data)
	vertex_count := int(content[len(content) - 2]) | int(content[len(content) - 1]) << 8
	if len(data) % 2 == 0 {
		hash := xxhash.XXH3_64(content[16:])
		for i in 0 ..< 8 {
			content[8 + i] = byte(hash >> uint(8 * i))
		}
	}

	path := fmt.tprintf("%s/%032x.lod", dir, lod.Key(1))
	write_err := os.write_entire_file(path, content)
	// libFuzzer's alarm signal can interrupt the write.
	for write_err == os.Platform_Error(linux.Errno.EINTR) {
		write_err = os.write_entire_file(path, content)
	}
	common.require(write_err == nil, fmt.tprintf("cache file written: %v", write_err))
	levels, ok := lod.cache_read(dir, lod.Key(1), vertex_count)
	if !ok {
		return
	}
	defer {
		for &level in levels {
			delete(level.indices)
		}
		delete(levels)
	}

	common.require(len(levels) <= 6, "at most 6 levels")
	for level in levels {
		common.require(len(level.indices) % 3 == 0, "index count is a multiple of 3")
		for index in level.indices {
			common.require(int(index) < vertex_count, "index in range")
		}
	}
}
