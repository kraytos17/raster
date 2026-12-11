package render

// Per-render counters mirroring C++ SceneRenderDiagnostics (plain u64:
// the serial path is single-threaded and tiled merges happen at the
// worker-completion barrier, never concurrently). Field order matches the
// bench print order.
SceneRenderDiagnostics :: struct {
	source_triangles:                u64,
	frustum_rejected_triangles:      u64,
	clipped_triangles:               u64,
	prepared_triangles:              u64,
	rasterized_triangle_submissions: u64,
	source_chunks:                   u64,
	frustum_rejected_chunks:         u64,
	hiz_culled_camera_submissions:   u64,
}

diagnostics_reset :: proc(diagnostics: ^SceneRenderDiagnostics) {
	diagnostics^ = {}
}

SceneRenderDiagnostics_Local :: struct {
	source_triangles:                u64,
	frustum_rejected_triangles:      u64,
	clipped_triangles:               u64,
	prepared_triangles:              u64,
	rasterized_triangle_submissions: u64,
	source_chunks:                   u64,
	frustum_rejected_chunks:         u64,
}

diagnostics_merge :: proc(local: ^SceneRenderDiagnostics_Local, target: ^SceneRenderDiagnostics) {
	if target == nil {
		return
	}

	target.source_triangles += local.source_triangles
	target.frustum_rejected_triangles += local.frustum_rejected_triangles
	target.clipped_triangles += local.clipped_triangles
	target.prepared_triangles += local.prepared_triangles
	target.rasterized_triangle_submissions += local.rasterized_triangle_submissions
	target.source_chunks += local.source_chunks
	target.frustum_rejected_chunks += local.frustum_rejected_chunks
}
