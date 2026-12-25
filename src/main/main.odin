package main

import "core:fmt"
import "core:os"
import "src:memory"
import cam "src:render/camera"
import "src:render/tiled"

WIDTH :: 640

HEIGHT :: 480

DEMO_WIDTH :: 1280
DEMO_HEIGHT :: 720

MIN_EXTENT :: 32

MAX_EXTENT :: 8192

MOUSE_SENSITIVITY :: 0.0025

MAX_FRAME_DT :: 0.25

DEFAULT_FPS :: 60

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
	options, args_ok := parse_cli_args(os.args[1:])
	if !args_ok {
		return false
	}
	if !check_term_protocol_env(options, env_lookup_adapter) {
		return false
	}

	loaded: App_Assets
	defer app_assets_destroy(&loaded)

	tile_renderer: tiled.Tile_Renderer
	camera := cam.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	if !tiled.tile_renderer_init(&tile_renderer, 0) {
		fmt.eprintln("raster-odin: tile renderer setup failed")
		return false
	}

	defer tiled.tile_renderer_destroy(&tile_renderer)
	if options.demo {
		return run_demo(options, &tile_renderer)
	}
	if !load_app_assets(options, &loaded, &tile_renderer, &camera) {
		return false
	}

	fb, fb_err := memory.framebuffer_init_ex(options.width, options.height, true)
	if fb_err != .None {
		fmt.eprintln("raster-odin: framebuffer setup failed:", fb_err)
		return false
	}

	defer memory.framebuffer_destroy(&fb)
	scene := App_Scene {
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
		return run_terminal(&fb, &scene, camera, options)
	}
	return run_window(&fb, &scene, camera, options)
}
