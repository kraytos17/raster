package catalogue

import "core:math"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
SMALL :: `# comment
[First]
> About them.
Duck | 4,212 | CC0 | | A duck
Hall | 9 | CC0 | distance=0.4 yaw=90 at=0,-0.5,1 | Inside

[Charts]
Grid | 1 | CC0 | yaw=0 zoom=2 | A grid
`

@(test)
test_catalogue_reads_sections_and_views :: proc(t: ^testing.T) {
	list, bad := parse(strings.clone(SMALL))
	defer destroy(&list)
	testing.expect_value(t, bad, 0)
	testing.expect_value(t, len(list.sections), 2)
	testing.expect_value(t, list.sections[0], Section{"First", "About them."})

	duck, _ := find(&list, "Duck")
	testing.expect_value(t, duck.view, DEFAULT_VIEW)
	testing.expect_value(t, duck.note, "A duck")
	hall, _ := find(&list, "Hall")
	testing.expect_value(t, hall.view.distance, f32(0.4))
	testing.expect_value(t, hall.view.yaw, f32(math.PI / 2))
	testing.expect_value(t, hall.view.at, [3]f32{0, -0.5, 1})
	_, found := find(&list, "Goose")
	testing.expect(t, !found, "not listed")

	// Somebody's own model comes after the others, but before the charts.
	order := [4]int {
		rank(&list, "Duck"),
		rank(&list, "Hall"),
		rank(&list, "Mine"),
		rank(&list, "Grid"),
	}
	testing.expectf(
		t,
		order[0] < order[1] && order[1] < order[2] && order[2] < order[3],
		"%v",
		order,
	)
}

@(test)
test_catalogue_points_at_the_bad_line :: proc(t: ^testing.T) {
	cases := []string {
		"Duck | 1 | CC0 | | before any section",
		"[A]\nDuck | 1 | CC0 | too few",
		"[A]\nDuck | 1 | CC0 | | too | many",
		"[A]\nDuck | 1 | CC0 | yaw | no value",
		"[A]\nDuck | 1 | CC0 | yaw=left | no number",
		"[A]\nDuck | 1 | CC0 | at=1,2 | two of three",
		"[A]\nDuck | 1 | CC0 | at=1,2,3,4 | four of three",
		"[A]\nDuck | 1 | CC0 | zoom=0 | nowhere",
		"[A]\nDuck | 1 | CC0 | size=2 | unknown",
	}
	for source in cases {
		list, bad := parse(strings.clone(source))
		defer destroy(&list)
		testing.expectf(t, bad == strings.count(source, "\n") + 1, "%q: line %d", source, bad)
	}
}

@(test)
test_panorama_settings :: proc(t: ^testing.T) {
	list, ok := parse_panoramas(strings.clone("# c\nlawn | 1.5 | 0.8 | Grass\n"))
	defer destroy_panoramas(&list)
	testing.expect(t, ok, "read")
	lawn, first := find_panorama(&list, "lawn")
	testing.expect_value(t, lawn, Panorama{"lawn", "Grass", 1.5, 0.8})
	other, last := find_panorama(&list, "mine")
	testing.expect_value(t, other, DEFAULT_PANORAMA)
	testing.expect(t, first < last, "unlisted come last")
	for source in ([]string{"lawn | 1 | 2", "lawn | x | 2 | a", "lawn | 1 | -1 | a", "lawn | 0 | 1 | a", "l | 1 | 2 | a | b"}) {
		bad, bad_ok := parse_panoramas(strings.clone(source))
		defer destroy_panoramas(&bad)
		testing.expectf(t, !bad_ok, "%q", source)
	}

	bundled, bundled_ok := load_panoramas()
	defer destroy_panoramas(&bundled)
	testing.expect(t, bundled_ok, PANORAMAS_PATH)
	data, err := os.read_entire_file("scripts/assets-showcase.txt", context.temp_allocator)
	testing.expect(t, err == nil, "list of downloads")
	for entry in bundled.entries {
		file := strings.concatenate({"panoramas/", entry.name, ".hdr"}, context.temp_allocator)
		testing.expectf(
			t,
			strings.contains(string(data), file),
			"%s is not downloaded",
			entry.name,
		)
	}
}

// Every downloaded model is listed once, and the documentation is up to date.
@(test)
test_the_catalogue_is_complete :: proc(t: ^testing.T) {
	list, ok := load()
	defer destroy(&list)
	testing.expect(t, ok, PATH)
	listed := 0
	for manifest in ([]string{"scripts/assets-core.txt", "scripts/assets-showcase.txt"}) {
		data, err := os.read_entire_file(manifest, context.temp_allocator)
		testing.expect(t, err == nil, manifest)
		rest := string(data)
		for line in strings.split_lines_iterator(&rest) {
			fields := strings.fields(line, context.temp_allocator)
			if len(fields) != 3 || !strings.has_prefix(fields[1], "models/") {
				continue
			}

			file := fields[1][strings.last_index_byte(fields[1], '/') + 1:]
			if !strings.has_suffix(file, ".glb") && !strings.has_suffix(file, ".gltf") {
				continue
			}
			_, found := find(&list, file[:strings.last_index_byte(file, '.')])
			testing.expectf(t, found, "%s is not in the catalogue", file)
			listed += 1
		}
	}
	testing.expect_value(t, len(list.entries), listed)

	document, err := os.read_entire_file("docs/sample-models.md", context.temp_allocator)
	testing.expect(t, err == nil, "documentation")
	updated, marked := update_document(&list, string(document), context.temp_allocator)
	testing.expect(t, marked, "the marks around the tables")
	testing.expect(t, updated == string(document), "out of date: run just catalogue")
}
