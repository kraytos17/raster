package gltf

// Decoding and mip-building textures is most of a load, and each texture is
// independent. They are built ahead on several threads; the material decoder
// then takes them in its own order, with its own error handling. Every use of an
// image shares its texels.

import "core:encoding/json"
import "core:sync"
import "core:thread"
import "core:time"
import "src:asset"
import "src:logs"
import "src:texture"

@(private = "file")
MAX_BUILD_THREADS :: 8

@(private)
Texture_Job :: struct {
	source:      int, // image index
	color_space: texture.Color_Space,
	tex:         texture.Texture, // with the default sampler
	err:         asset.Error,
}

// A material object's texture slot: the extension that holds it ("" for the
// core material) and its key there.
@(private = "file")
Texture_Slot :: struct {
	extension, key: string,
	color_space:    texture.Color_Space,
}

@(private = "file")
TEXTURE_SLOTS := [?]Texture_Slot {
	{"pbrMetallicRoughness", "baseColorTexture", .Srgb},
	{"pbrMetallicRoughness", "metallicRoughnessTexture", .Encoded_Bytes},
	{"", "emissiveTexture", .Srgb},
	{"", "normalTexture", .Encoded_Bytes},
	{"", "occlusionTexture", .Encoded_Bytes},
	{"KHR_materials_clearcoat", "clearcoatTexture", .Encoded_Bytes},
	{"KHR_materials_clearcoat", "clearcoatRoughnessTexture", .Encoded_Bytes},
	{"KHR_materials_specular", "specularTexture", .Encoded_Bytes},
	{"KHR_materials_specular", "specularColorTexture", .Srgb},
	{"KHR_materials_sheen", "sheenColorTexture", .Srgb},
	{"KHR_materials_retroreflection", "retroreflectionTexture", .Encoded_Bytes},
	{"KHR_materials_sheen", "sheenRoughnessTexture", .Encoded_Bytes},
	{"KHR_materials_anisotropy", "anisotropyTexture", .Encoded_Bytes},
	{"KHR_materials_iridescence", "iridescenceTexture", .Encoded_Bytes},
	{"KHR_materials_iridescence", "iridescenceThicknessTexture", .Encoded_Bytes},
	{"KHR_materials_transmission", "transmissionTexture", .Encoded_Bytes},
	{"KHR_materials_volume", "thicknessTexture", .Encoded_Bytes},
}

// The object holding a slot of `material`, if the material has it.
@(private = "file")
slot_parent :: proc(material: json.Object, extension: string) -> (parent: json.Object, ok: bool) {
	if extension == "" {
		return material, true
	}

	parent = material
	if extension != "pbrMetallicRoughness" {
		extensions := field(material, "extensions") or_return
		parent = as_object(extensions) or_return
	}

	value := field(parent, extension) or_return
	return as_object(value)
}

// One job per image and colour space that the listed materials use.
// Malformed entries are skipped: the decoder reports them.
@(private = "file")
collect_jobs :: proc(doc: ^Doc, material_indices: []int) -> []Texture_Job {
	materials, materials_err := array_field(doc.root, "materials")
	if materials_err != .None {
		return nil
	}

	textures, textures_err := array_field(doc.root, "textures")
	if textures_err != .None {
		return nil
	}

	jobs := make([dynamic]Texture_Job, doc_scratch_allocator(doc))
	for material_index in material_indices {
		if material_index < 0 {
			continue
		}

		material, material_err := object_at(materials, material_index)
		if material_err != .None {
			continue
		}
		for slot in TEXTURE_SLOTS {
			parent := slot_parent(material, slot.extension) or_continue
			value := field(parent, slot.key) or_continue
			info := as_object(value) or_continue
			if slot.key == "occlusionTexture" && occlusion_is_packed(doc, material) {
				continue
			}

			index, index_err := int_field(info, "index", -1)
			if index_err != .None || index < 0 {
				continue
			}

			texture_obj, texture_err := object_at(textures, index)
			if texture_err != .None {
				continue
			}

			source, source_err := texture_source_index(texture_obj)
			if source_err == .None && find_job(jobs[:], source, slot.color_space) == nil {
				append(&jobs, Texture_Job{source = source, color_space = slot.color_space})
			}
		}
	}
	return jobs[:]
}

@(private)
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
	doc:        ^Doc,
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
build_worker :: proc(data: rawptr) {
	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread("texture")
	queue := (^Build_Queue)(data)
	context.allocator = queue.doc.allocator
	run_jobs(queue)
}

// Builds the textures of the listed materials ahead of decoding them. The
// threads only read `doc`; its allocator must be safe to share between them.
@(private)
prebuild_textures :: proc(doc: ^Doc, material_indices: []int, pack_above := PACK_ABOVE) {
	start := time.tick_now()
	doc.prebuilt = collect_jobs(doc, material_indices)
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
	workers: [MAX_BUILD_THREADS - 1]^thread.Thread
	wanted := clamp(len(queue.doc.prebuilt), 1, MAX_BUILD_THREADS) - 1
	missing := 0
	for &worker in workers[:wanted] {
		// A thread that fails to start leaves its share to the others.
		worker = thread.create_and_start_with_data(queue, build_worker)
		if worker == nil {
			missing += 1
		}
	}
	if missing > 0 {
		logs.info(
			.Gltf,
			"%d of %d texture threads did not start, loading is slower",
			missing,
			wanted,
		)
	}

	run_jobs(queue)
	for worker in workers {
		if worker != nil {
			thread.join(worker)
			thread.destroy(worker)
		}
	}
}

// Lets go of the textures; those that materials took live on in them.
@(private)
destroy_prebuilt :: proc(doc: ^Doc) {
	for &job in doc.prebuilt {
		if job.err == .None {
			texture.destroy(&job.tex)
		}
	}
	doc.prebuilt = nil
}
