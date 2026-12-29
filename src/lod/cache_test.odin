package lod

import "core:os"
import "core:slice"
import "core:testing"
import "core:time"
import meshes "src:mesh"

@(private = "file")
temporary_directory :: proc(t: ^testing.T) -> string {
	directory, err := os.make_directory_temp("", "raster-lod-*", context.allocator)
	testing.expectf(t, err == nil, "temporary directory: %v", err)
	return directory
}

@(private = "file")
file_names :: proc(directory: string) -> (paths: [dynamic]string) {
	paths = make([dynamic]string, context.temp_allocator)
	files, _ := os.read_all_directory_by_path(directory, context.temp_allocator)
	for file in files {
		append(&paths, file.fullpath)
	}
	return paths
}

@(private = "file")
destroy_all :: proc(chains: []Chain) {
	for &chain in chains {
		destroy(&chain)
	}
	delete(chains)
}

@(private = "file")
expect_same :: proc(t: ^testing.T, got, want: []Chain, loc := #caller_location) {
	for &chain, i in want {
		testing.expect_value(t, got[i].center, chain.center, loc)
		testing.expect_value(t, got[i].radius, chain.radius, loc)
		if !testing.expect_value(t, len(got[i].levels), len(chain.levels), loc) {
			return
		}
		for &level, k in chain.levels {
			testing.expect_value(t, got[i].levels[k].error, level.error, loc)
			same := slice.equal(got[i].levels[k].indices[:], level.indices[:])
			testing.expectf(t, same, "indices of level %d", k, loc = loc)
		}
	}
}

@(test)
test_cached_levels_match_and_survive_damage :: proc(t: ^testing.T) {
	directory := temporary_directory(t)
	defer delete(directory)
	defer os.remove_all(directory)
	mesh := sphere(80)
	defer meshes.destroy(&mesh)
	list := []^meshes.Mesh{&mesh}
	want := build(list)
	defer destroy_all(want)

	first := build(list, directory)
	defer destroy_all(first)
	expect_same(t, first, want)
	paths := file_names(directory)
	if !testing.expect_value(t, len(paths), 1) {
		return
	}

	// Another error in the file shows that it is what the next build uses.
	key := mesh_key(&mesh)
	marked, found := cache_read(directory, key, len(mesh.positions))
	testing.expect(t, found, "stored levels")
	marked[0].error = 0.5
	cache_write(directory, key, marked[:])
	stored := build(list, directory)
	defer destroy_all(stored)
	testing.expect_value(t, stored[0].levels[0].error, 0.5)
	for &level in marked {
		delete(level.indices)
	}
	delete(marked)

	data, _ := os.read_entire_file(paths[0], context.allocator)
	defer delete(data)
	data[len(data) / 2] ~= 1
	for damaged in ([][]byte{data, data[:len(data) - 5], data[:7], {}}) {
		testing.expect(t, os.write_entire_file(paths[0], damaged) == nil, "damaged file")
		again := build(list, directory)
		defer destroy_all(again)
		expect_same(t, again, want)
	}

	// A changed mesh must not get the levels of the old one.
	mesh.positions[7].x += 0.01
	changed := build(list, directory)
	defer destroy_all(changed)
	testing.expect_value(t, len(file_names(directory)), 2)
}

@(test)
test_unusable_cache_directory_still_builds :: proc(t: ^testing.T) {
	mesh := sphere(80)
	defer meshes.destroy(&mesh)
	chains := build({&mesh}, "/dev/null/raster-odin")
	defer destroy_all(chains)
	testing.expect(t, len(chains[0].levels) >= 2, "levels without a cache")
}

// A stored file whose hash is right but whose indices reach past the mesh is
// made again instead of being used.
@(test)
test_crafted_cache_with_bad_indices_is_made_again :: proc(t: ^testing.T) {
	directory := temporary_directory(t)
	defer delete(directory)
	defer os.remove_all(directory)
	mesh := sphere(80)
	defer meshes.destroy(&mesh)
	list := []^meshes.Mesh{&mesh}
	want := build(list)
	defer destroy_all(want)

	bogus := make([dynamic]u32)
	defer delete(bogus)
	for i in 0 ..< 300 {
		append(&bogus, u32(len(mesh.positions) + i))
	}
	cache_write(directory, mesh_key(&mesh), []Level{{bogus, 0}})
	built := build(list, directory)
	defer destroy_all(built)
	expect_same(t, built, want)
}

@(test)
test_trimming_removes_the_oldest_files :: proc(t: ^testing.T) {
	directory := temporary_directory(t)
	defer delete(directory)
	defer os.remove_all(directory)
	now := time.now()
	indices := make([dynamic]u32, 100)
	defer delete(indices)
	for age in 0 ..< 4 {
		cache_write(directory, Key(age), {{indices, 0}})
	}
	for path in file_names(directory) {
		// The name ends in the key: .../0000000N.lod
		age := time.Duration(path[len(path) - len(".lod") - 1] - '0')
		when_made := time.time_add(now, -age * time.Hour)
		os.change_times(path, when_made, when_made)
	}

	cache_trim(directory, 1000)
	paths := file_names(directory)
	testing.expect_value(t, len(paths), 2)
	for path in paths {
		testing.expect(t, path[len(path) - len(".lod") - 1] < '2', "the newest stay")
	}
}
