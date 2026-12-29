package tables

import "core:os"
import "core:strings"
import "core:testing"
import "src:catalogue"

// Every downloaded model is listed once, and the documentation is up to date.
@(test)
test_the_catalogue_is_complete :: proc(t: ^testing.T) {
	list, ok := catalogue.load()
	defer catalogue.destroy(&list)
	testing.expect(t, ok, catalogue.PATH)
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
			_, found := catalogue.find(&list, file[:strings.last_index_byte(file, '.')])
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
