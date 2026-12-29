package lod

// Simplified versions of dense meshes, for views that show their triangles
// smaller than anyone can see. They are made by meshoptimizer (native/meshoptimizer).

import "core:c"
import "core:math"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import "src:camera"
import "src:logs"
import meshes "src:mesh"
import "src:vmath"

foreign import lib {"../../bin/native/libraster_native.a", "system:stdc++"}

@(default_calling_convention = "c", private = "file")
foreign lib {
	meshopt_simplifyWithAttributes :: proc(out, indices: [^]u32, index_count: c.size_t, positions: [^]f32, vertex_count, position_stride: c.size_t, attributes: [^]f32, attribute_stride: c.size_t, weights: [^]f32, attribute_count: c.size_t, locks: [^]u8, target_index_count: c.size_t, target_error: f32, options: u32, result_error: ^f32) -> c.size_t ---
	meshopt_simplifyScale :: proc(positions: [^]f32, vertex_count, stride: c.size_t) -> f32 ---
}

// Meshes with fewer triangles are drawn as they are.
MIN_TRIANGLES :: 2048

// Each level has about half the triangles of the one before.
@(private)
MAX_LEVELS :: 6

// A level that keeps more than this of the one before is not worth its memory.
@(private = "file")
MIN_REDUCTION :: 0.8

// The largest deviation of a level, as a part of the mesh's extent.
@(private = "file")
MAX_ERROR :: 0.02

@(private = "file")
MAX_THREADS :: 8

Level :: struct {
	indices: [dynamic]u32, // into the vertices of the full mesh
	error:   f32, // how far its surface strays from the full one, in mesh units
}

// The levels of one mesh, finest first. None for a mesh that has no use for them.
Chain :: struct {
	levels: [dynamic]Level,
	center: vmath.Vec3,
	radius: f32, // of the sphere around the mesh
}

destroy :: proc(chain: ^Chain) {
	for &level in chain.levels {
		delete(level.indices)
	}
	delete(chain.levels)
	chain^ = {}
}

// What the simplifier weighs besides positions: normals, then uvs.
@(private = "file")
ATTRIBUTES :: 5

@(private = "file")
build_chain :: proc(mesh: ^meshes.Mesh, cache: string) -> (chain: Chain, made: bool) {
	count := len(mesh.positions)
	if mesh.topology != .Triangles || len(mesh.indices) < 3 * MIN_TRIANGLES || count == 0 {
		return {}, false
	}

	low, high := mesh.positions[0], mesh.positions[0]
	for p in mesh.positions {
		for axis in 0 ..< 3 {
			low[axis], high[axis] = min(low[axis], p[axis]), max(high[axis], p[axis])
		}
	}

	chain.center = (low + high) * 0.5
	chain.radius = vmath.length(high - low) * 0.5
	key: Key
	if cache != "" {
		key = mesh_key(mesh)
		if levels, stored := cache_read(cache, key, count); stored {
			chain.levels = levels
			return chain, false
		}
	}

	chain.levels = simplify(mesh)
	if cache != "" {
		cache_write(cache, key, chain.levels[:])
	}
	return chain, true
}

@(private = "file")
simplify :: proc(mesh: ^meshes.Mesh) -> (levels: [dynamic]Level) {
	count := len(mesh.positions)
	attributes := make([][ATTRIBUTES]f32, count)
	defer delete(attributes)
	for &attribute, i in attributes {
		if i < len(mesh.normals) {
			n := mesh.normals[i]
			attribute[0], attribute[1], attribute[2] = n.x, n.y, n.z
		}
		if i < len(mesh.uvs) {
			attribute[3], attribute[4] = mesh.uvs[i].x, mesh.uvs[i].y
		}
	}

	// Reflections show a bent normal long before the outline shows a moved edge.
	weights := [ATTRIBUTES]f32{2, 2, 2, 0.5, 0.5}
	positions := ([^]f32)(raw_data(mesh.positions))
	scale := meshopt_simplifyScale(positions, uint(count), size_of(vmath.Vec3))
	from := mesh.indices[:]
	error: f32
	for _ in 0 ..< MAX_LEVELS {
		level := Level {
			indices = make([dynamic]u32, len(from)),
		}

		strayed: f32
		kept := meshopt_simplifyWithAttributes(
			raw_data(level.indices),
			raw_data(from),
			uint(len(from)),
			positions,
			uint(count),
			size_of(vmath.Vec3),
			([^]f32)(raw_data(attributes)),
			size_of([ATTRIBUTES]f32),
			&weights[0],
			ATTRIBUTES,
			nil,
			uint(len(from) / 6 * 3),
			MAX_ERROR,
			0,
			&strayed,
		)
		if kept == 0 || f32(kept) > MIN_REDUCTION * f32(len(from)) {
			logs.debug(
				.Lod,
				"level %d stops at %d of %d indices, too little saved",
				len(levels) + 1,
				kept,
				len(from),
			)
			delete(level.indices)
			break
		}

		resize(&level.indices, int(kept))
		shrink(&level.indices)
		// Each level strays from the one before, so the errors add up at worst.
		error += strayed * scale
		level.error = error
		append(&levels, level)
		if kept < 3 * MIN_TRIANGLES {
			break
		}
		from = levels[len(levels) - 1].indices[:]
	}
	return levels
}

@(private = "file")
Queue :: struct {
	meshes: []^meshes.Mesh,
	chains: []Chain,
	cache:  string,
	next:   int, // atomic
	made:   int, // atomic, how many chains were not in the cache
}

@(private = "file")
run :: proc(data: rawptr) {
	queue := (^Queue)(data)
	for {
		index := sync.atomic_add(&queue.next, 1)
		if index >= len(queue.meshes) {
			return
		}

		made: bool
		queue.chains[index], made = build_chain(queue.meshes[index], queue.cache)
		sync.atomic_add(&queue.made, int(made))
	}
}
@(private = "file")
run_thread :: proc(data: rawptr) {
	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread("simplifier")
	run(data)
}

// The levels of every mesh, made on several threads. Destroy each and delete the
// slice, with this allocator, which must be safe to share between threads. Levels
// are kept in the directory `cache` and taken from it when they are there; ""
// always makes them.
build :: proc(list: []^meshes.Mesh, cache := "") -> []Chain {
	start := time.tick_now()
	if cache != "" {
		os.make_directory_all(cache)
		if !os.is_dir(cache) {
			logs.info(
				.Lod,
				"cannot create the cache directory %q, levels are made again at every start",
				cache,
			)
		}
	}

	chains := make([]Chain, len(list))
	queue := Queue {
		meshes = list,
		chains = chains,
		cache  = cache,
	}

	workers: [MAX_THREADS - 1]^thread.Thread
	for &worker, i in workers[:clamp(len(list), 1, MAX_THREADS) - 1] {
		// A thread that fails to start leaves its share to the others.
		worker = thread.create_and_start_with_data(&queue, run_thread, context)
		if worker == nil {
			logs.debug(.Lod, "simplifier thread %d did not start, the others do its share", i)
		}
	}

	run(&queue)
	for worker in workers {
		if worker != nil {
			thread.join(worker)
			thread.destroy(worker)
		}
	}
	if cache != "" && sync.atomic_load(&queue.made) > 0 {
		cache_trim(cache)
	}
	simplified, level_count := 0, 0
	for chain in chains {
		simplified += int(len(chain.levels) > 0)
		level_count += len(chain.levels)
	}
	logs.debug(
		.Lod,
		"%d of %d meshes have simpler versions, %d levels, %d meshes simplified anew, in %.1f ms",
		simplified,
		len(list),
		level_count,
		sync.atomic_load(&queue.made),
		time.duration_milliseconds(time.tick_since(start)),
	)
	return chains
}

// The coarsest level that strays less than `pixels` on a screen `height` pixels
// high from anywhere in the mesh's sphere, or nil for the full mesh.
select :: proc(chain: ^Chain, cam: camera.Camera, height: int, pixels: f32) -> (level: ^Level) {
	fov_y := cam.fov_y if cam.fov_y > 0 else camera.DEFAULT_FOV_Y
	nearest := vmath.length(chain.center - cam.position) - chain.radius
	if !(nearest > 0) {
		return nil
	}

	// World size of a pixel at the nearest point.
	allowed := pixels * nearest * 2 * math.tan(fov_y / 2) / f32(height)
	for &candidate in chain.levels {
		if candidate.error > allowed {
			break
		}
		level = &candidate
	}
	return level
}
