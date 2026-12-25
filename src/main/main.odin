package main

import "core:fmt"
import "core:os"
import "src:app/cli"
import "src:app/demo"
import scenes "src:app/scene"
import "src:app/tty"
import "src:app/window"
import cameras "src:camera"
import "src:framebuffer"
import "src:tiled"

main :: proc() {
	if !run() {
		os.exit(1)
	}
}

// Parses the arguments, loads the scene and runs a loop. False, with the reason
// printed, when any of those failed. A procedure of its own so that the
// deferred teardown runs before the process exits.
@(private = "file")
run :: proc() -> bool {
	options, args_ok := cli.parse(os.args[1:])
	if !args_ok {
		return false
	}
	if !cli.check_term_protocol_env(options, tty.env_lookup_adapter) {
		return false
	}

	loaded: scenes.Assets
	defer scenes.destroy(&loaded)

	tile_renderer: tiled.Renderer
	camera := cameras.Camera {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	if !tiled.renderer_init(&tile_renderer, 0) {
		fmt.eprintln("raster-odin: tile renderer setup failed")
		return false
	}

	defer tiled.renderer_destroy(&tile_renderer)
	if options.demo {
		return demo.run(options, &tile_renderer)
	}
	if !scenes.load(options, &loaded, &tile_renderer, &camera) {
		return false
	}

	fb, fb_err := framebuffer.init_ex(options.width, options.height, true)
	if fb_err != .None {
		fmt.eprintln("raster-odin: framebuffer setup failed:", fb_err)
		return false
	}

	defer framebuffer.destroy(&fb)
	scene := scenes.Scene {
		mesh          = &loaded.mesh,
		tex           = &loaded.tex,
		submeshes     = &loaded.submeshes,
		white         = &loaded.white,
		tile_renderer = &tile_renderer,
		environment   = &loaded.environment if loaded.has_environment else nil,
		soft_shadows  = !options.hard_shadows,
		use_gltf      = options.gltf_path != "",
		lights        = loaded.lights,
		variant_index = loaded.variant_index,
	}
	if options.term_mode {
		return tty.run(&fb, &scene, camera, options)
	}
	return window.run(&fb, &scene, camera, options)
}
