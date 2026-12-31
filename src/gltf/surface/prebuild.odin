package surface

// Decoding and mip-building textures is most of a load, and each texture is
// independent. They are built ahead on several threads; the material decoder
// then takes them in its own order, with its own error handling. Every use of an
// image shares its texels.

import "core:encoding/json"
import "core:sync"
import "core:time"
import "src:asset"
import "src:executor"
import "src:gltf/document"
import "src:logs"
import mats "src:material"
import "src:pbr"
import "src:texture"

@(private = "file")
MAX_BUILD_THREADS :: #config(RASTER_LOAD_THREADS, 8)

Texture_Job :: struct {
	source:      int, // image index
	color_space: texture.Color_Space,
	tex:         texture.Texture, // with the default sampler
	err:         asset.Error,
}

// A parsed document and the textures built ahead of decoding its materials.
Source :: struct {
	using file: ^document.Doc,
	prebuilt:   []Texture_Job,
}

// A material object's texture slot: the extension that holds it ("" for the
// core material) and its key there.
collect_jobs :: proc(doc: ^document.Doc, material_indices: []int) -> []Texture_Job {
	materials, materials_err := document.array_field(doc.root, "materials")
	if materials_err != .None {
		return nil
	}

	textures, textures_err := document.array_field(doc.root, "textures")
	if textures_err != .None {
		return nil
	}

	jobs := make([dynamic]Texture_Job, document.doc_scratch_allocator(doc))
	for material_index in material_indices {
		if material_index < 0 {
			continue
		}

		material, material_err := document.object_at(materials, material_index)
		if material_err != .None {
			continue
		}

		ext_obj, ext_ok := material["extensions"].(json.Object)
		_, has_ext_field := material["extensions"]
		for slot in pbr.Texture_Slot {
			source := SLOT_SOURCES[slot]
			parent, has_parent, _ := resolve_slot_parent(
				material,
				ext_obj,
				has_ext_field && ext_ok,
				source.parent,
			)
			if !has_parent {
				continue
			}

			value := parent[source.key] or_continue
			info := (value).(json.Object) or_continue
			if slot == .Occlusion && occlusion_is_packed(doc, material) {
				continue
			}

			color_space := mats.slot_space[slot]
			index, index_err := document.int_field(info, "index", -1)
			if index_err != .None || index < 0 {
				continue
			}

			texture_obj, texture_err := document.object_at(textures, index)
			if texture_err != .None {
				continue
			}

			source_index, source_err := texture_source_index(texture_obj)
			if source_err == .None && find_job(jobs[:], source_index, color_space) == nil {
				append(&jobs, Texture_Job{source = source_index, color_space = color_space})
			}
		}
	}
	return jobs[:]
}

find_job :: proc(
	jobs: []Texture_Job,
	source: int,
	color_space: texture.Color_Space,
) -> ^Texture_Job {
	for &job in jobs {
		if job.source == source && job.color_space == color_space {
			return &job
		}
	}
	return nil
}

// Texture memory above which a model's opaque textures are packed: it saves a
// quarter, and costs a few percent of the frame time.
@(private = "file")
PACK_ABOVE :: 256 << 20

@(private = "file")
Build_Queue :: struct {
	doc:        ^Source,
	next:       int, // atomic
	bytes:      int, // atomic, of the textures built so far
	pack_above: int,
}

@(private = "file")
run_jobs :: proc(queue: ^Build_Queue) {
	for {
		index := sync.atomic_add(&queue.next, 1)
		if index >= len(queue.doc.prebuilt) {
			return
		}

		job := &queue.doc.prebuilt[index]
		if job.err == .None && len(job.tex.levels) == 0 {
			job.tex, job.err = build_texture(queue.doc, job.source, job.color_space)
			size := 0
			for level in job.tex.levels {
				size += len(level.texels) * size_of(u32)
			}
			sync.atomic_add(&queue.bytes, size)
		}
		if job.err == .None && sync.atomic_load(&queue.bytes) > queue.pack_above {
			// On failure the texture stays as it is, or partly packed: both work.
			if pack_err := texture.pack_opaque(&job.tex); pack_err != .None {
				logs.info(
					.Gltf,
					"image %d stays partly unpacked, using more memory: %v",
					job.source,
					pack_err,
				)
			}
		}
	}
}

@(private = "file")
build_worker :: proc(queue: ^Build_Queue, worker: int) {
	context.allocator = queue.doc.allocator
	run_jobs(queue)
}

// Builds the textures of the listed materials ahead of decoding them. The
// threads only read `doc`; its allocator must be safe to share between them.
prebuild_textures :: proc(doc: ^Source, material_indices: []int, pack_above := PACK_ABOVE) {
	start := time.tick_now()
	doc.prebuilt = collect_jobs(doc.file, material_indices)
	queue := Build_Queue {
		doc        = doc,
		pack_above = pack_above,
	}

	run_queue(&queue)
	// Once more for those built before the total was known to be too much.
	if sync.atomic_load(&queue.bytes) > pack_above {
		run_queue(&queue)
	}

	bytes := sync.atomic_load(&queue.bytes)
	logs.debug(
		.Gltf,
		"%d textures built, %.1f MB before packing (packed: %v), %.1f ms",
		len(doc.prebuilt),
		f64(bytes) / (1 << 20),
		bytes > pack_above,
		time.duration_milliseconds(time.tick_since(start)),
	)
}

@(private = "file")
run_queue :: proc(queue: ^Build_Queue) {
	sync.atomic_store(&queue.next, 0)
	wanted := clamp(len(queue.doc.prebuilt), 1, MAX_BUILD_THREADS) - 1
	missing := executor.fan_out(wanted, queue, build_worker, "texture")
	if missing > 0 {
		logs.info(
			.Gltf,
			"%d of %d texture threads did not start, loading is slower",
			missing,
			wanted,
		)
	}
}

// Lets go of the textures; those that materials took live on in them.
destroy_prebuilt :: proc(doc: ^Source) {
	for &job in doc.prebuilt {
		if job.err == .None {
			texture.destroy(&job.tex)
		}
	}
	doc.prebuilt = nil
}
