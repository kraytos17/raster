package main

import "core:os"
import "core:slice"
import "core:time"
import meshes "src:mesh"
import "src:tiled"

// Whether the named RASTER_* variable is present, whatever its value.
env_set :: proc(name: string) -> bool {
	_, present := os.lookup_env_alloc(name, context.temp_allocator)
	return present
}

// The median of the samples and its median absolute deviation, without
// disturbing the caller's slice.
median_mad :: proc(times: []f64) -> (median, mad: f64) {
	sorted := make([]f64, len(times), context.temp_allocator)
	copy(sorted, times)
	slice.sort(sorted)
	median = sorted[len(sorted) / 2]
	deviations := make([]f64, len(sorted), context.temp_allocator)
	for value, i in sorted {
		deviations[i] = abs(value - median)
	}

	slice.sort(deviations)
	return median, deviations[len(deviations) / 2]
}

tick_ms :: proc(start: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_since(start))
}

// Warmups, then one timed run per slot of times, through prepare (untimed)
// and frame. Returns the median run time.
sample_ms :: proc(
	$T: typeid,
	warmups: int,
	times: []f64,
	data: ^T,
	frame: proc(_: ^T) -> bool,
	prepare: proc(_: ^T) = nil,
) -> (
	median_ms: f64,
	ok: bool,
) #optional_ok {
	for _ in 0 ..< warmups {
		if prepare != nil {
			prepare(data)
		}
		if !frame(data) {
			return 0, false
		}
	}
	for i in 0 ..< len(times) {
		if prepare != nil {
			prepare(data)
		}

		start := time.tick_now()
		if !frame(data) {
			return 0, false
		}
		times[i] = tick_ms(start)
	}

	median_ms, _ = median_mad(times)
	return median_ms, true
}

// A tile renderer with the environment's hierarchical-Z and deferred picks.
bench_renderer_init :: proc(renderer: ^tiled.Renderer, workers: int) -> bool {
	if !tiled.renderer_init(renderer, workers) {
		return false
	}

	renderer.state.use_hierarchical_z = env_set("RASTER_HIZ")
	renderer.state.use_deferred_shading = !env_set("RASTER_NO_DEFERRED")
	return true
}

// The bundled sphere every scene benchmark renders.
load_sphere :: proc() -> meshes.Mesh {
	mesh, err := meshes.load_obj("assets/models/clipping_sphere.obj")
	if err != .None {
		bench_fail("could not load bundled clipping sphere OBJ")
	}
	return mesh
}
