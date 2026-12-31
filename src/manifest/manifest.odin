package manifest

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "src:asset"

// The most read_file takes in.
MAX_FILE_BYTES :: 1 << 30

// Reads a file that another file names. Only a regular file of at most
// MAX_FILE_BYTES is read: a path can lead to a device that never ends.
read_file :: proc(path: string, allocator := context.allocator) -> (data: []byte, err: os.Error) {
	info := os.stat(path, context.temp_allocator) or_return
	if info.type != .Regular || info.size > MAX_FILE_BYTES {
		return nil, .Invalid_File
	}
	return os.read_entire_file(path, allocator)
}

// Joins a descriptor-relative path. Absolute and empty paths are invalid.
// The returned string is allocated with `allocator` and owned by the caller.
resolve_texture_path :: proc(
	base_directory, relative: string,
	allocator := context.allocator,
) -> (
	path: string,
	err: asset.Error,
) {
	if len(relative) == 0 || filepath.is_abs(relative) {
		return "", asset.fail(
			.Material,
			.InvalidMaterialPath,
			"path %q must be relative to %q and not empty",
			relative,
			base_directory,
		)
	}

	joined, join_err := filepath.join({base_directory, relative}, allocator)
	if join_err != nil {
		return "", asset.fail(
			.Material,
			.AllocationFailed,
			"cannot join %q and %q: %v",
			base_directory,
			relative,
			join_err,
		)
	}
	return joined, .None
}

// A finite number.
parse_finite :: proc(token: string) -> (value: f32, ok: bool) {
	value = strconv.parse_f32(token) or_return
	return value, !math.is_nan(value) && !math.is_inf(value)
}

trim_line :: proc(text: string) -> string {
	return strings.trim(text, " \t\r\n")
}

// The key and value of one descriptor line: the key runs to the first space
// or tab, the value is the trimmed rest. Ok is false without a separator.
next_entry :: proc(line: string) -> (key, value: string, ok: bool) {
	separator := strings.index_any(line, " \t")
	if separator < 0 {
		return "", "", false
	}
	return line[:separator], trim_line(line[separator + 1:]), true
}

has_space :: proc(text: string) -> bool {
	return strings.index_any(text, " \t") >= 0
}

// Next non-empty, comment-stripped line from `rest` (advanced in place), or
// ok=false at end of input.
next_line :: proc(rest: ^string) -> (line: string, ok: bool) {
	for raw, more := strings.split_lines_iterator(rest);
	    more;
	    raw, more = strings.split_lines_iterator(rest) {
		line = trim_line(raw)
		if comment := strings.index_byte(line, '#'); comment >= 0 {
			line = trim_line(line[:comment])
		}
		if len(line) > 0 {
			return line, true
		}
	}
	return "", false
}
