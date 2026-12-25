package asset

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
