package main

import "core:os"
import "src:app/cli"
import scenes "src:app/scene"
import "src:app/tty"
import "src:app/window"
import cameras "src:camera"
import "src:framebuffer"
import "src:logs"
import "src:tiled"

main :: proc() {
	options, args_ok := cli.parse(os.args[1:])
	if !args_ok || !cli.check_term_protocol_env(options, tty.env_lookup_adapter) {
		os.exit(1)
	}

	config, config_ok := cli.log_config(options, tty.env_lookup_adapter)
	if !config_ok {
		os.exit(1)
	}

	logs.init(config)
	context.assertion_failure_proc = logs.failed_assertion
	log_start()
	ok := run(options)
	logs.shutdown(ok)
	if !ok {
		os.exit(1)
	}
}

// Loads the scene and runs a loop. False, with the reason logged, when either failed.
// A procedure of its own so that the deferred teardown runs before the process exits.
@(private = "file")
run :: proc(options: cli.Options) -> bool {
	loaded: scenes.Assets
	defer scenes.destroy(&loaded)

	tile_renderer: tiled.Renderer
	camera := cameras.Camera {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	if !tiled.renderer_init(&tile_renderer, 0) {
		logs.error(.App, "the renderer could not start its threads")
		return false
	}

	defer tiled.renderer_destroy(&tile_renderer)
	if !options.term_mode {
		return window.run(options, &tile_renderer)
	}
	if !scenes.load(options, &loaded, &tile_renderer, &camera) {
		return false
	}

	fb, fb_err := framebuffer.init_ex(options.width, options.height, true)
	if fb_err != .None {
		logs.error(.App, "no framebuffer of %dx%d: %v", options.width, options.height, fb_err)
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
		openness      = &loaded.openness,
		soft_shadows  = !options.hard_shadows,
		use_gltf      = options.gltf_path != "",
		lights        = loaded.lights,
		variant_index = loaded.variant_index,
		authored      = loaded.authored_cam.fov_y > 0,
	}
	return tty.run(&fb, &scene, camera, options)
}
