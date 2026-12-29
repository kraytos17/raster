package lod

// Levels kept on disk between runs, one file per mesh. A file is named after a
// hash of everything its levels were made from, so a mesh that changed has another
// file, and the ones it leaves behind are removed when the directory gets full.

import "core:fmt"
import "core:hash/xxhash"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "src:logs"
import meshes "src:mesh"

// Raise when the simplifier, or what it is asked for, changes.
@(private = "file")
VERSION :: 1

@(private = "file")
MAGIC :: u32(0x31444F4C) // "LOD1"

@(private = "file")
SUFFIX :: ".lod"

// The size the directory is trimmed to, oldest files first.
@(private = "file")
MAX_BYTES :: 512 << 20

// A file is this, then a Stored_Level for each level, then their indices.
@(private = "file")
Header :: struct {
	magic, level_count: u32,
	content:            u64, // hash of all that follows
}

@(private = "file")
Stored_Level :: struct {
	index_count: u32,
	error:       f32,
}

@(private)
Key :: xxhash.XXH3_128_hash

// Where levels are kept for this user, or "" without a cache directory.
cache_directory :: proc(allocator := context.allocator) -> string {
	base, err := os.user_cache_dir(context.temp_allocator)
	if err != nil || base == "" {
		logs.info(
			.Lod,
			"no cache directory for this user (%v), levels are made again at every start",
			err,
		)
		return ""
	}
	return strings.concatenate({base, "/raster-odin/lod"}, allocator)
}

@(private)
mesh_key :: proc(mesh: ^meshes.Mesh) -> Key {
	parts := [?]Key {
		VERSION,
		xxhash.XXH3_128(slice.to_bytes(mesh.positions[:])),
		xxhash.XXH3_128(slice.to_bytes(mesh.normals[:])),
		xxhash.XXH3_128(slice.to_bytes(mesh.uvs[:])),
		xxhash.XXH3_128(slice.to_bytes(mesh.indices[:])),
	}
	return xxhash.XXH3_128(slice.to_bytes(parts[:]))
}

// To be deleted: the threads that ask for it share one temporary allocator.
@(private = "file")
file_path :: proc(directory: string, key: Key) -> string {
	return fmt.aprintf("%s/%032x%s", directory, key, SUFFIX)
}

// The levels stored under `key`. False if there are none, or the file is damaged.
@(private)
cache_read :: proc(
	directory: string,
	key: Key,
	vertex_count: int,
) -> (
	levels: [dynamic]Level,
	ok: bool,
) {
	path := file_path(directory, key)
	defer delete(path)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return nil, false
	}

	defer delete(data)
	header: Header
	if len(data) < size_of(header) {
		logs.info(
			.Lod,
			"cache file %q has %d bytes, its header needs %d, the levels are made again",
			path,
			len(data),
			size_of(header),
		)
		return nil, false
	}

	mem.copy(&header, raw_data(data), size_of(header))
	rest := data[size_of(header):]
	if header.magic != MAGIC ||
	   header.level_count > MAX_LEVELS ||
	   header.content != xxhash.XXH3_64(rest) {
		logs.info(
			.Lod,
			"cache file %q is damaged or of another version (magic %x, %d levels), the levels are made again",
			path,
			header.magic,
			header.level_count,
		)
		return nil, false
	}

	table: [MAX_LEVELS]Stored_Level
	table_bytes := int(header.level_count) * size_of(Stored_Level)
	if len(rest) < table_bytes {
		logs.info(
			.Lod,
			"cache file %q is damaged (table of %d bytes in %d), the levels are made again",
			path,
			table_bytes,
			len(rest),
		)
		return nil, false
	}

	mem.copy(&table, raw_data(rest), table_bytes)
	rest = rest[table_bytes:]
	for stored in table[:header.level_count] {
		need := int(stored.index_count) * size_of(u32)
		if stored.index_count % 3 != 0 || need < 0 || need > len(rest) {
			logs.info(
				.Lod,
				"cache file %q is damaged (%d indices in %d bytes), the levels are made again",
				path,
				stored.index_count,
				len(rest),
			)
			for &level in levels {
				delete(level.indices)
			}

			delete(levels)
			return nil, false
		}
		level := Level {
			indices = make([dynamic]u32, stored.index_count),
			error   = stored.error,
		}

		bytes := slice.to_bytes(level.indices[:])
		copy(bytes, rest[:need])
		rest = rest[need:]
		bad := false
		for index in level.indices {
			if int(index) >= vertex_count {
				bad = true
				break
			}
		}
		if bad {
			logs.info(
				.Lod,
				"cache file %q is damaged (an index reaches past %d vertices), the levels are made again",
				path,
				vertex_count,
			)

			delete(level.indices)
			for &kept in levels {
				delete(kept.indices)
			}

			delete(levels)
			return nil, false
		}
		append(&levels, level)
	}
	return levels, true
}

// Stores `levels` under `key`. A failure only means they are made again.
@(private)
cache_write :: proc(directory: string, key: Key, levels: []Level) {
	size := size_of(Header) + len(levels) * size_of(Stored_Level)
	for level in levels {
		size += len(level.indices) * size_of(u32)
	}

	data := make([]byte, size)
	defer delete(data)

	rest := data[size_of(Header):]
	for level in levels {
		stored := Stored_Level{u32(len(level.indices)), level.error}
		rest = rest[copy(rest, mem.ptr_to_bytes(&stored)):]
	}
	for level in levels {
		rest = rest[copy(rest, slice.to_bytes(level.indices[:])):]
	}

	header := Header{MAGIC, u32(len(levels)), xxhash.XXH3_64(data[size_of(Header):])}
	copy(data, mem.ptr_to_bytes(&header))

	// Moved into place when complete, so that no reader sees half a file.
	path := file_path(directory, key)
	defer delete(path)

	partial := fmt.aprintf("%s.%d-%d", path, os.get_pid(), os.get_current_thread_id())
	defer delete(partial)
	if os.write_entire_file(partial, data) != nil || os.rename(partial, path) != nil {
		logs.debug(
			.Lod,
			"cannot store %d KB in %q, the levels are made again next time",
			size / 1024,
			path,
		)
		os.remove(partial)
	}
}

// Removes the oldest files until the directory holds at most `limit` bytes.
@(private)
cache_trim :: proc(directory: string, limit: i64 = MAX_BYTES) {
	files, err := os.read_all_directory_by_path(directory, context.temp_allocator)
	if err != nil {
		logs.debug(.Lod, "cannot list the cache directory %q: %v", directory, err)
		return
	}

	total: i64
	for file in files {
		total += file.size
	}
	if total <= limit {
		return
	}

	before := total
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {
		return time.diff(a.modification_time, b.modification_time) > 0
	})
	for file in files {
		if total <= limit {
			logs.debug(.Lod, "cache trimmed from %d MB to %d MB", before >> 20, total >> 20)
			return
		}
		// Unfinished files count and go like any other.
		if strings.contains(file.name, SUFFIX) && os.remove(file.fullpath) == nil {
			total -= file.size
		}
	}
	logs.debug(
		.Lod,
		"cache trimmed from %d MB to %d MB, the limit is %d MB",
		before >> 20,
		total >> 20,
		limit >> 20,
	)
}
