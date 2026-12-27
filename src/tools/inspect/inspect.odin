package inspect

// Checks the sample assets: that every download is there and as listed, and that the
// renderer can load it.

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "src:catalogue"
import environments "src:environment"
import "src:gltf"
import materials "src:material"

MANIFESTS := [?]string{"scripts/assets-core.txt", "scripts/assets-showcase.txt"}

@(private = "file")
MATERIAL_DIR :: "assets/materials"

@(private = "file")
Tally :: struct {
	files, models, materials, panoramas: int,
	missing, bad:                        int,
}

// Prints what is wrong; true if nothing is.
run :: proc() -> bool {
	list, listed := catalogue.load()
	if !listed {
		fmt.eprintln("tools: could not read", catalogue.PATH)
		return false
	}

	defer catalogue.destroy(&list)
	tally: Tally
	for manifest in MANIFESTS {
		text, err := os.read_entire_file(manifest, context.allocator)
		if err != nil {
			fmt.eprintfln("tools: could not read %s: %v", manifest, os.error_string(err))
			return false
		}

		defer delete(text)
		check_manifest(string(text), "assets", &list, &tally)
	}

	check_materials(&tally)
	fmt.printfln(
		"%d files, %d models, %d materials, %d panoramas: %d missing, %d bad",
		tally.files,
		tally.models,
		tally.materials,
		tally.panoramas,
		tally.missing,
		tally.bad,
	)
	if tally.missing + tally.bad > 0 {
		fmt.println("just fetch-showcase downloads what is missing or damaged")
		return false
	}
	return true
}

@(private = "file")
complain :: proc(tally: ^Tally, format: string, args: ..any) {
	fmt.printfln(format, ..args)
	tally.bad += 1
}

@(private = "file")
check_manifest :: proc(text, dir: string, list: ^catalogue.Catalogue, tally: ^Tally) {
	// All files first: a model is loaded with those it refers to.
	models := make([dynamic]string)
	defer delete(models)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}

		fields := strings.fields(line, context.temp_allocator)
		if len(fields) != 3 {
			complain(tally, "not a digest, a path and an address: %s", line)
			continue
		}

		path := strings.concatenate({dir, "/", fields[1]}, context.temp_allocator)
		if !check_file(path, fields[0], tally) {
			continue
		}
		if strings.has_suffix(path, ".glb") || strings.has_suffix(path, ".gltf") {
			append(&models, path)
		}
	}
	for path in models {
		check_model(path, list, tally)
	}
	free_all(context.temp_allocator)
}

// Whether the file has the digest, and is a readable panorama if it is one.
@(private = "file")
check_file :: proc(path, digest: string, tally: ^Tally) -> bool {
	tally.files += 1
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.println("missing:", path)
		tally.missing += 1
		return false
	}

	defer delete(data)
	sum: [hash.MAX_DIGEST_SIZE]byte
	found := hash.hash_bytes_to_buffer(.SHA256, data, sum[:])
	if string(hex.encode(found, context.temp_allocator)) != digest {
		complain(tally, "not the file that is listed: %s", path)
		return false
	}
	if strings.has_suffix(path, ".hdr") {
		pixels, _, _, hdr_err := environments.load_hdr(data)
		delete(pixels)
		tally.panoramas += 1
		if hdr_err != .None {
			complain(tally, "%s: %v", path, hdr_err)
		}
	}
	return true
}

@(private = "file")
check_model :: proc(path: string, list: ^catalogue.Catalogue, tally: ^Tally) {
	tally.models += 1
	submeshes, err := gltf.load(path)
	if err != .None {
		complain(tally, "%s: %v", path, err)
		return
	}

	defer gltf.destroy(&submeshes)
	triangles := 0
	for sub in submeshes {
		triangles += len(sub.mesh.indices) / 3
	}

	file := path[strings.last_index_byte(path, '/') + 1:]
	entry, found := catalogue.find(list, file[:strings.last_index_byte(file, '.')])
	if !found {
		complain(tally, "%s is not in the catalogue", path)
		return
	}

	said, _ := strings.remove_all(entry.triangles, ",", context.temp_allocator)
	if fmt.tprint(triangles) != said {
		complain(tally, "%s: %d triangles, listed as %s", path, triangles, entry.triangles)
	}
}

@(private = "file")
check_materials :: proc(tally: ^Tally) {
	infos, err := os.read_all_directory_by_path(MATERIAL_DIR, context.temp_allocator)
	if err != nil {
		complain(tally, "%s: %v", MATERIAL_DIR, os.error_string(err))
		return
	}
	for info in infos {
		if !strings.has_suffix(info.name, ".rmat") {
			continue
		}

		tally.materials += 1
		path := strings.concatenate({MATERIAL_DIR, "/", info.name}, context.temp_allocator)
		material, load_err := materials.load(path)
		if load_err != .None {
			complain(tally, "%s: %v", path, load_err)
			continue
		}
		materials.destroy(&material)
	}
}
