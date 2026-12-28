package asset

import "src:logs"

Error :: enum {
	None,
	FileNotFound,
	FileReadFailed,
	MalformedImage,
	UnsupportedFormat,
	AllocationFailed,
	FileWriteFailed,
	MalformedVertex,
	MalformedFace,
	UnsupportedFaceIndex,
	IndexOutOfBounds,
	EmptyMesh,
	MalformedMaterial,
	InvalidMaterialPath,
	MalformedGltf,
	UnsupportedGltf,
}

// Logs why something failed, for whoever reads the log, and returns `err`. Only the
// caller knows whether it matters, so this is no error in the log.
fail :: proc(
	area: logs.Area,
	err: Error,
	format: string,
	args: ..any,
	loc := #caller_location,
) -> Error {
	logs.debug(area, format, ..args, loc = loc)
	return err
}
