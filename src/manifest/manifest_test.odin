package manifest

import "core:testing"
import "src:asset"
import "src:targa"

// Blank and comment lines are skipped, trailing comments and CRLF stripped.
@(test)
test_next_line_yields_only_content :: proc(t: ^testing.T) {
	rest := "# head\r\n\n \t \n  a 1  # note\r\nb#\n   # indented\n\tc 2"
	for want in ([]string{"a 1", "b", "c 2"}) {
		line, ok := next_line(&rest)
		testing.expect(t, ok, "line expected")
		testing.expect_value(t, line, want)
	}
	_, ok := next_line(&rest)
	testing.expect(t, !ok, "end of input")
	empty := ""
	_, ok = next_line(&empty)
	testing.expect(t, !ok, "empty input")
}

@(test)
test_resolve_texture_path_is_relative_to_the_descriptor :: proc(t: ^testing.T) {
	path, err := resolve_texture_path("assets/materials", "../textures/a.tga")
	testing.expect_value(t, err, asset.Error.None)
	testing.expect_value(t, path, "assets/textures/a.tga")
	delete(path)

	for bad in ([]string{"", "/etc/passwd"}) {
		_, bad_err := resolve_texture_path("assets", bad)
		testing.expectf(t, bad_err == .InvalidMaterialPath, "%q: %v", bad, bad_err)
	}
}

// The test runner reports whatever is left allocated.
@(test)
test_release_images_frees_every_image :: proc(t: ^testing.T) {
	images: [dynamic]targa.Image
	for _ in 0 ..< 3 {
		append(&images, targa.Image{1, 1, make([]u32, 1)})
	}
	release_images(&images)
}
