package content

// Loading off the main thread, so the window keeps drawing. The thread fills its
// own Loader and nothing else: no SDL, no renderer, none of the window's state.

import "core:c"
import "core:strings"
import "core:thread"
import "src:asset"
import environments "src:environment"
import "src:logs"
import materials "src:material"
import "src:texture"

when ODIN_OS == .Linux {
	foreign import libc "system:c"

	@(default_calling_convention = "c", private = "file")
	foreign libc {
		malloc_trim :: proc(pad: c.size_t) -> c.int ---
	}
}

Request_Kind :: enum {
	Model,
	Image, // a picture or a panorama, as it looks
	Picture,
	Panorama,
	Material,
}

Request :: struct {
	kind:     Request_Kind,
	path:     string, // owned by the loader
	// A model added to the list for this request, or an image newly asked for
	// rather than one reloaded at another exposure.
	dropped:  bool,
	exposure: f32, // of a panorama
}

// What a finished load hands back.
Loaded :: union {
	^Model,
	texture.Texture,
	Sky,
	^materials.Loaded,
}

Loader :: struct {
	thread:       ^thread.Thread, // nil when idle
	request:      Request,
	variant:      string, // of a model, from the arguments
	hard_shadows: bool,
	result:       Loaded, // nil unless the load worked
	error:        asset.Error,
}

// Starts loading what `request` names; its path is copied. The loader must be
// idle.
loader_start :: proc(loader: ^Loader, request: Request, variant := "", hard_shadows := false) {
	loader^ = {
		request      = request,
		variant      = variant,
		hard_shadows = hard_shadows,
	}

	loader.request.path = strings.clone(request.path)
	loader.thread = thread.create_and_start_with_poly_data(loader, load_worker)
}

@(private = "file")
load_worker :: proc(loader: ^Loader) {
	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread("loader")
	switch loader.request.kind {
	case .Model:
		model := new(Model)
		ok: bool
		ok, loader.error = model_load(
			model,
			loader.request.path,
			loader.variant,
			loader.hard_shadows,
		)
		if ok {
			loader.result = model
		} else {
			free(model)
		}
	case .Image, .Picture, .Panorama:
		image: Image
		image, loader.error = image_load(loader.request)
		switch value in image {
		case texture.Texture:
			loader.result = value
		case Sky:
			loader.result = value
		}
	case .Material:
		surface := new(materials.Loaded)
		surface^, loader.error = materials.load(loader.request.path)
		if loader.error == .None {
			loader.result = surface
		} else {
			free(surface)
		}
	}
	// `scene.load` says so itself for a model.
	if loader.error != .None && loader.request.kind != .Model {
		logs.error(.Load, "could not load %q: %v", loader.request.path, loader.error)
	}
	// Decoding leaves behind hundreds of megabytes that the C library would keep.
	when ODIN_OS == .Linux {
		malloc_trim(0)
	}
}

// True once, when a load has finished: its request, result and error are then
// the caller's, until loader_release.
loader_poll :: proc(loader: ^Loader) -> bool {
	if loader.thread == nil || !thread.is_done(loader.thread) {
		return false
	}

	thread.destroy(loader.thread)
	loader.thread = nil
	return true
}

// Blocks until the running load has finished, then as loader_poll.
loader_wait :: proc(loader: ^Loader) -> bool {
	if loader.thread == nil {
		return false
	}

	thread.join(loader.thread)
	return loader_poll(loader)
}

// Frees what a finished load left behind, a result nobody took included.
loader_release :: proc(loader: ^Loader) {
	switch &result in loader.result {
	case ^Model:
		model_destroy(result)
		free(result)
	case ^materials.Loaded:
		materials.destroy(result)
		free(result)
	case texture.Texture:
		texture.destroy(&result)
	case Sky:
		environments.destroy_ibl(&result.environment)
	}

	delete(loader.request.path)
	loader^ = {}
}

// Waits for a running load and throws it away.
loader_destroy :: proc(loader: ^Loader) {
	if loader_wait(loader) {
		loader_release(loader)
	}
}

// What went wrong, in words for the person who dropped the file.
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
