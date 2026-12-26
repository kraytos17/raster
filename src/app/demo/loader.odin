package demo

// Loading off the main thread, so the window keeps drawing. The thread fills its
// own Loader and nothing else: no SDL, no renderer, none of the demo's state.

import "base:intrinsics"
import "core:strings"
import "core:thread"
import "src:app/cli"
import "src:asset"

@(private)
Request :: struct {
	path:    string, // owned by the loader
	dropped: bool, // the path was added to the list for this request
}

@(private)
Loader :: struct {
	thread:  ^thread.Thread, // nil when idle
	done:    bool, // set by the thread, atomic
	request: Request,
	options: cli.Options,
	result:  ^Model, // nil if the load failed
	error:   asset.Error,
}

// Starts loading the model at `path`. The loader must be idle.
@(private)
loader_start :: proc(loader: ^Loader, path: string, dropped: bool, options: cli.Options) {
	loader^ = {
		request = {strings.clone(path), dropped},
		options = options,
		result  = new(Model),
	}
	loader.thread = thread.create_and_start_with_data(loader, load_worker)
}

@(private = "file")
load_worker :: proc(data: rawptr) {
	loader := (^Loader)(data)
	ok: bool
	ok, loader.error = model_load(loader.result, loader.options, loader.request.path)
	if !ok {
		free(loader.result)
		loader.result = nil
	}
	intrinsics.atomic_store(&loader.done, true)
}

// True once, when a load has finished: its request, result and error are then
// the caller's, until loader_release.
@(private)
loader_poll :: proc(loader: ^Loader) -> bool {
	if loader.thread == nil || !intrinsics.atomic_load(&loader.done) {
		return false
	}

	thread.destroy(loader.thread)
	loader.thread = nil
	return true
}

// Blocks until the running load has finished, then as loader_poll.
@(private)
loader_wait :: proc(loader: ^Loader) -> bool {
	if loader.thread == nil {
		return false
	}

	thread.join(loader.thread)
	return loader_poll(loader)
}

// Frees what a finished load left behind, a result nobody took included.
@(private)
loader_release :: proc(loader: ^Loader) {
	if loader.result != nil {
		model_destroy(loader.result)
		free(loader.result)
	}

	delete(loader.request.path)
	loader^ = {}
}

// Waits for a running load and throws it away.
@(private)
loader_destroy :: proc(loader: ^Loader) {
	if loader_wait(loader) {
		loader_release(loader)
	}
}

// What went wrong, in words for the person who dropped the file.
@(private)
error_text :: proc(err: asset.Error) -> string {
	#partial switch err {
	case .FileNotFound:
		return "file not found"
	case .FileReadFailed:
		return "cannot read file"
	case .MalformedImage:
		return "a texture is damaged"
	case .MalformedGltf:
		return "the file is damaged"
	case .UnsupportedGltf:
		return "uses a glTF feature this viewer lacks"
	case .AllocationFailed:
		return "not enough memory"
	}
	return "unsupported file"
}
