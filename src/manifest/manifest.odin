package manifest

import "core:path/filepath"
import "core:strings"
import "src:asset"
import "src:targa"
import "src:texture"

has_material_separator :: proc(text: string) -> bool {
	return strings.index_any(text, " \t") >= 0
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

map_authored_error :: proc(err: texture.Error) -> asset.Error {
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return asset.fail(.Material, .AllocationFailed, "texture setup failed: %v", err)
	case .Authored_Chain_Empty,
	     .Authored_Trailing_Levels,
	     .Authored_Dimensions,
	     .Authored_Chain_Incomplete,
	     .Invalid_Dimensions,
	     .Pixel_Count_Mismatch,
	     .Empty_Mip_Chain:
		return asset.fail(.Material, .MalformedMaterial, "texture setup failed: %v", err)
	}
	return asset.fail(
		.Material,
		.MalformedMaterial,
		"texture setup failed with an unknown error: %v",
		err,
	)
}

release_images :: proc(images: ^[dynamic]targa.Image) {
	for image in images^ {
		delete(image.pixels)
	}
	delete(images^)
}
