package main

import "core:fmt"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:render"
import cam "src:render/camera"
import "src:render/tiled"

App_Scene :: struct {
	mesh:          ^assets.Mesh,
	tex:           ^texture.Texture2D,
	submeshes:     ^[dynamic]gltf.Submesh,
	white:         ^texture.Texture2D,
	tile_renderer: ^tiled.Tile_Renderer,
	environment:   ^assets.Ibl_Environment, // nil = flat ambient
	soft_shadows:  bool,
	use_gltf:      bool,
	anim_time:     f32,
	anim_index:    int,
	anim_count:    int,
	lights:        [dynamic]gltf.Light,
	variant_index: int,
}

render_app_scene :: proc(
	scene: ^App_Scene,
	fb: ^memory.Framebuffer,
	camera: cam.FREE_LOOK_CAMERA,
) -> bool {
	if scene.use_gltf {
		anim_count, ok := render.render_gltf_frame(
			fb,
			{
				submeshes = scene.submeshes,
				white = scene.white,
				lights = scene.lights[:],
				renderer = scene.tile_renderer,
				environment = scene.environment,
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
	return render.render_obj_frame(fb, scene.mesh, scene.tex, scene.tile_renderer, camera)
}

// Why a loop stopped early. The zero value means it did not.
@(private)
View_Failure :: struct {
	what:  string,
	cause: memory.Framebuffer_Error,
}

@(private)
report_failure :: proc(failure: View_Failure) {
	if failure.cause != .None {
		fmt.eprintfln("raster-odin: %s: %v", failure.what, failure.cause)
	} else if failure.what != "" {
		fmt.eprintfln("raster-odin: %s", failure.what)
	}
}

// Draws one frame into `frame`: through `samples` when supersampling, else
// tonemapped and optionally anti-aliased, which replaces frame.color. Returns
// why it failed, for the caller to report once it can be seen.
@(private)
draw_view :: proc(
	scene: ^App_Scene,
	frame, samples: ^memory.Framebuffer,
	camera: cam.FREE_LOOK_CAMERA,
	supersample, antialias: bool,
) -> View_Failure {
	if supersample {
		fit_err := memory.framebuffer_fit_samples(samples, frame.width, frame.height)
		if fit_err != .None {
			return {"supersampling failed", fit_err}
		}
	}
	if !render_app_scene(scene, samples if supersample else frame, camera) {
		return {what = "render failed"}
	}
	return present_view(scene.tile_renderer, frame, samples, supersample, antialias)
}

// Turns a rendered HDR frame into display pixels in frame.color: resolved from
// `samples` when supersampled, else tonemapped and optionally anti-aliased.
@(private)
present_view :: proc(
	renderer: ^tiled.Tile_Renderer,
	frame, samples: ^memory.Framebuffer,
	supersample, antialias: bool,
) -> View_Failure {
	if supersample {
		tiled.present_supersampled_tiled(samples, frame.color, renderer)
	} else {
		tiled.present_tonemap_tiled(frame, renderer)
	}
	if antialias && !supersample {
		pixels, ok := tiled.antialias_tiled(frame, renderer)
		if !ok {
			return {what = "anti-aliasing failed: out of memory"}
		}
		frame.color = pixels
	}
	return {}
}
