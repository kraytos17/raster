package content

import "core:os"
import "core:testing"

// A new directory of this test's own; the caller removes it with remove_dir.
@(private)
make_dir :: proc(t: ^testing.T) -> string {
	dir, err := os.make_directory_temp("", "raster-content-*", context.temp_allocator)
	testing.expect(t, err == nil, "temporary directory")
	return dir
}

@(private)
remove_dir :: proc(dir: string) {
	os.remove_all(dir)
}

// Writes `data` as `name` in `dir` and returns its path.
@(private)
write_file :: proc(t: ^testing.T, dir, name: string, data: []byte) -> string {
	path, path_err := os.join_path({dir, name}, context.temp_allocator)
	testing.expect(t, path_err == nil, "path")
	testing.expect(t, os.write_entire_file(path, data) == nil, "written")
	return path
}
