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

// Draws one frame into `frame`: through `samples` when supersampling, else
// tonemapped and optionally anti-aliased, which replaces frame.color. Prints
// why it failed.
@(private)
draw_view :: proc(
	scene: ^App_Scene,
	frame, samples: ^memory.Framebuffer,
	camera: cam.FREE_LOOK_CAMERA,
	supersample, antialias: bool,
) -> bool {
	if supersample {
		fit_err := memory.framebuffer_fit_samples(samples, frame.width, frame.height)
		if fit_err != .None {
			fmt.eprintln("raster-odin: supersampling failed:", fit_err)
			return false
		}
	}
	if !render_app_scene(scene, samples if supersample else frame, camera) {
		fmt.eprintln("raster-odin: render failed")
		return false
	}
	if supersample {
		tiled.present_supersampled_tiled(samples, frame.color, scene.tile_renderer)
	} else {
		tiled.present_tonemap_tiled(frame, scene.tile_renderer)
	}
	if antialias && !supersample {
		pixels, ok := tiled.antialias_tiled(frame, scene.tile_renderer)
		if !ok {
			fmt.eprintln("raster-odin: anti-aliasing failed: out of memory")
			return false
		}
		frame.color = pixels
	}
	return true
}
