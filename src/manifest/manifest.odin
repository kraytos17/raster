package manifest

import "core:path/filepath"
import "src:asset"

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
