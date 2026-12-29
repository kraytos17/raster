package scene

import cameras "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:logs"
import meshes "src:mesh"
import "src:openness"
import "src:render"
import "src:texture"
import "src:tiled"

Scene :: struct {
	mesh:          ^meshes.Mesh,
	tex:           ^texture.Texture,
	submeshes:     ^[dynamic]gltf.Submesh,
	white:         ^texture.Texture,
	tile_renderer: ^tiled.Renderer,
	environment:   ^environments.Ibl, // nil = flat ambient
	openness:      ^openness.Volume, // where the model blocks reflections
	soft_shadows:  bool,
	use_gltf:      bool,
	anim_time:     f32,
	anim_index:    int,
	anim_count:    int,
	lights:        [dynamic]gltf.Light,
	variant_index: int,
	authored:      bool, // the file's own camera sets the starting view
}

render_scene :: proc(scene: ^Scene, fb: ^framebuffer.Framebuffer, camera: cameras.Camera) -> bool {
	if scene.use_gltf {
		anim_count, ok := render.gltf_frame(
			fb,
			{
				submeshes = scene.submeshes,
				white = scene.white,
				lights = scene.lights[:],
				renderer = scene.tile_renderer,
				environment = scene.environment,
				openness = scene.openness,
				soft_shadows = scene.soft_shadows,
				variant_index = scene.variant_index,
				anim_time = scene.anim_time,
				anim_index = scene.anim_index,
			},
			camera,
		)

		scene.anim_count = anim_count
		return ok
	}
	return render.obj_frame(fb, scene.mesh, scene.tex, scene.tile_renderer, camera)
}

// Why a loop stopped early. The zero value means it did not.
Failure :: struct {
	what:  string,
	cause: framebuffer.Error,
}

report :: proc(failure: Failure) {
	if failure.cause != .None {
		logs.error(.Render, "%s: %v", failure.what, failure.cause)
	} else if failure.what != "" {
		logs.error(.Render, "%s", failure.what)
	}
}

// Draws one frame into `frame`: through `samples` when supersampling, else
// tonemapped and optionally anti-aliased, which replaces frame.color. Returns
// why it failed, for the caller to report once it can be seen.
draw :: proc(
	scene: ^Scene,
	frame, samples: ^framebuffer.Framebuffer,
	camera: cameras.Camera,
	supersample, antialias: bool,
) -> Failure {
	if supersample {
		fit_err := framebuffer.fit_samples(samples, frame.width, frame.height)
		if fit_err != .None {
			return {"supersampling failed", fit_err}
		}
	}
	if !render_scene(scene, samples if supersample else frame, camera) {
		return {what = "render failed"}
	}
	return present(scene.tile_renderer, frame, samples, supersample, antialias)
}

// Turns a rendered HDR frame into display pixels in frame.color: resolved from
// `samples` when supersampled, else tonemapped and optionally anti-aliased.
present :: proc(
	renderer: ^tiled.Renderer,
	frame, samples: ^framebuffer.Framebuffer,
	supersample, antialias: bool,
	bloom := false,
) -> Failure {
	if bloom {
		tiled.bloom(samples if supersample else frame, renderer)
	}
	if supersample {
		tiled.supersample(samples, frame.color, renderer)
	} else {
		tiled.tonemap(frame, renderer)
	}
	if antialias && !supersample {
		pixels, ok := tiled.antialias(frame, renderer)
		if !ok {
			return {what = "anti-aliasing failed: out of memory"}
		}
		frame.color = pixels
	}
	return {}
}
