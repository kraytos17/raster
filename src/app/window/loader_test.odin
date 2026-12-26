package window

import "base:runtime"
import "core:testing"
import "src:app/cli"
import "src:app/scene"
import "src:asset"

@(test)
test_loader_hands_back_a_model_or_an_error_once :: proc(t: ^testing.T) {
	// The loading thread allocates from the heap, so free what it hands back there.
	context.allocator = runtime.heap_allocator()
	options, _ := cli.parse({})
	Case :: struct {
		path:  string,
		error: asset.Error,
	}
	for c in ([]Case{{scene.TEST_SHAPE, .None}, {"no_such_model.glb", .FileNotFound}}) {
		loader: Loader
		testing.expect(t, !loader_wait(&loader), "idle loader has nothing")
		loader_start(&loader, {kind = .Model, path = c.path}, options)
		testing.expect(t, loader_wait(&loader), "finishes")
		testing.expect(t, !loader_poll(&loader), "reported once")
		testing.expect_value(t, loader.error, c.error)
		testing.expectf(t, (loader.result != nil) == (c.error == .None), "%s: result", c.path)
		if loader.result != nil {
			testing.expect(t, loader.result.triangles > 0, "triangles counted")
			testing.expect_value(t, loader.result.draws, 1)
		}
		loader_release(&loader)
		testing.expect(t, loader.result == nil && loader.request.path == "", "left idle")
	}
}

@(test)
test_load_errors_are_told_apart :: proc(t: ^testing.T) {
	errors := []asset.Error {
		.FileNotFound,
		.FileReadFailed,
		.MalformedImage,
		.MalformedGltf,
		.UnsupportedGltf,
		.AllocationFailed,
		.UnsupportedFormat,
	}
	for a, i in errors {
		testing.expectf(t, error_text(a) != "", "%v has words", a)
		for b in errors[i + 1:] {
			testing.expectf(t, error_text(a) != error_text(b), "%v and %v read alike", a, b)
		}
	}
}
