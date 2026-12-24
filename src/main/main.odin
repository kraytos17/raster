package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:presenter"
import "src:render"
import cam "src:render/camera"
import "src:render/tiled"
import "src:vmath"
import "vendor:sdl3"

WIDTH :: 640
HEIGHT :: 480
MOUSE_SENSITIVITY :: 0.0025
MAX_FRAME_DT :: 0.25
DEFAULT_FPS :: 60

App_Scene :: struct {
	mesh:          ^assets.Mesh,
	tex:           ^texture.Texture2D,
	submeshes:     ^[dynamic]gltf.Submesh,
	white:         ^texture.Texture2D,
	tile_renderer: ^tiled.Tile_Renderer,
	environment:   ^assets.Ibl_Environment, // nil = flat ambient
	use_gltf:      bool,
	anim_time:     f32,
	anim_index:    int,
	anim_count:    int,
	lights:        [dynamic]gltf.Light,
	variant_index: int,
}

Variant_Resolve :: enum {
	Ok,
	Index_Out_Of_Range,
	Unknown_Name,
}

@(private)
resolve_variant_arg :: proc(
	arg: string,
	names: []string,
) -> (
	index: int,
	result: Variant_Resolve,
) {
	if arg == "" {
		return -1, .Ok
	}
	if parsed, ok_parse := strconv.parse_int(arg); ok_parse {
		if parsed < 0 || parsed >= len(names) {
			return -1, .Index_Out_Of_Range
		}
		return parsed, .Ok
	}
	for name, name_index in names {
		if name == arg {
			return name_index, .Ok
		}
	}
	return -1, .Unknown_Name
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

@(private)
Cli_Options :: struct {
	term_mode:     bool,
	gltf_path:     string,
	variant_arg:   string,
	glyphs:        presenter.Glyph_Mode,
	term_protocol: string,
	frame_limit:   int,
	fps:           int, // terminal frame cap, 0 = uncapped
}

@(private)
parse_cli_args :: proc(args: []string) -> (Cli_Options, bool) {
	frame_limit := 0
	term_mode := false
	gltf_path := ""
	gltf_missing := false
	variant_arg := ""
	variant_missing := false
	glyphs := presenter.Glyph_Mode.Quadrant
	glyphs_invalid := false
	term_protocol := ""
	term_protocol_missing := false
	fps := DEFAULT_FPS
	fps_invalid := false
	for index := 0; index < len(args); index += 1 {
		if args[index] == "--fps" {
			parsed, ok := -1, false
			if index + 1 < len(args) {
				parsed, ok = strconv.parse_int(args[index + 1])
				index += 1
			}
			if ok && parsed >= 0 {
				fps = parsed
			} else {
				fps_invalid = true
			}
		}
		if args[index] == "--terminal" {
			term_mode = true
		}
		if args[index] == "--gltf" {
			if index + 1 < len(args) {
				gltf_path = args[index + 1]
				index += 1
			} else {
				gltf_missing = true
			}
		}
		if args[index] == "--variant" {
			if index + 1 < len(args) {
				variant_arg = args[index + 1]
				index += 1
			} else {
				variant_missing = true
			}
		}
		if args[index] == "--glyphs" {
			if index + 1 < len(args) && args[index + 1] == "half" {
				glyphs = .Half
			} else if index + 1 < len(args) && args[index + 1] == "quad" {
				glyphs = .Quadrant
			} else if index + 1 < len(args) && args[index + 1] == "braille" {
				glyphs = .Braille
			} else {
				glyphs_invalid = true
			}
			if index + 1 < len(args) {
				index += 1
			}
		}
		if args[index] == "--term-protocol" {
			if index + 1 < len(args) {
				term_protocol = args[index + 1]
				index += 1
			} else {
				term_protocol_missing = true
			}
		}
		if args[index] == "--frames" && index + 1 < len(args) {
			if parsed, ok := strconv.parse_int(args[index + 1]); ok {
				frame_limit = parsed
			}
			index += 1
		}
	}
	if gltf_missing {
		fmt.eprintln("raster-odin: --gltf requires a path")
		return {}, false
	}
	if variant_missing {
		fmt.eprintln("raster-odin: --variant requires a name or index")
		return {}, false
	}
	if glyphs_invalid {
		fmt.eprintln("raster-odin: --options.glyphs requires 'quad', 'half', or 'braille'")
		return {}, false
	}
	if term_protocol_missing {
		fmt.eprintln("raster-odin: --term-protocol requires a value")
		return {}, false
	}
	if fps_invalid {
		fmt.eprintln("raster-odin: --fps requires a frame rate (0 = uncapped)")
		return {}, false
	}
	return Cli_Options {
			fps = fps,
			term_mode = term_mode,
			gltf_path = gltf_path,
			variant_arg = variant_arg,
			glyphs = glyphs,
			term_protocol = term_protocol,
			frame_limit = frame_limit,
		},
		true
}

@(private)
load_gltf_scene :: proc(
	options: Cli_Options,
	submeshes: ^[dynamic]gltf.Submesh,
	authored_cam: ^gltf.Authored_Camera,
	lights: ^[dynamic]gltf.Light,
	variant_names: ^[dynamic]string,
	white: ^texture.Texture2D,
	tile_renderer: ^tiled.Tile_Renderer,
	camera: ^cam.FREE_LOOK_CAMERA,
) -> (
	variant_index: int,
	ok: bool,
) {
	variant_index = -1
	loaded_subs, load_err := gltf.load(
		options.gltf_path,
		authored_camera = authored_cam,
		lights = lights,
		variant_names = variant_names,
	)
	if load_err != .None {
		fmt.eprintln(
			fmt.tprintf("raster-odin: could not load %s: %v", options.gltf_path, load_err),
		)
		return -1, false
	}
	if options.variant_arg != "" {
		resolved_index, resolve_result := resolve_variant_arg(
			options.variant_arg,
			variant_names[:],
		)
		switch resolve_result {
		case .Index_Out_Of_Range:
			fmt.eprintln(
				fmt.tprintf("raster-odin: variant index out of range: %s", options.variant_arg),
			)
			return -1, false
		case .Unknown_Name:
			fmt.eprintln(fmt.tprintf("raster-odin: unknown variant: %s", options.variant_arg))
			return -1, false
		case .Ok:
			variant_index = resolved_index
		}
	}

	submeshes^ = loaded_subs
	white_tex, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if white_err != .None {
		fmt.eprintln("raster-odin: texture setup failed:", white_err)
		return -1, false
	}

	white^ = white_tex
	initial_sun_toward, _, _ := tiled.authored_sun(lights[:])
	if !tiled.shadow_map_tiled_multi(
		&tile_renderer.state,
		tiled.scene_light_view_projection(initial_sun_toward),
		submeshes,
	) {
		fmt.eprintln("raster-odin: shadow map setup failed")
		return -1, false
	}
	if authored_cam.fov_y > 0 {
		camera^ = cam.free_look_camera_from_forward(
			authored_cam.position,
			authored_cam.forward,
			authored_cam.fov_y,
			authored_cam.near,
			authored_cam.far,
		)
	} else {
		camera^ = render.gltf_scene_framed_camera(submeshes, f32(WIDTH) / f32(HEIGHT))
	}
	return variant_index, true
}

main :: proc() {
	options, args_ok := parse_cli_args(os.args[1:])
	if !args_ok {
		return
	}

	mesh: assets.Mesh
	submeshes: [dynamic]gltf.Submesh
	authored_cam: gltf.Authored_Camera
	lights: [dynamic]gltf.Light
	defer delete(lights)

	variant_names: [dynamic]string
	defer {
		for name in variant_names {
			delete(name)
		}
		delete(variant_names)
	}

	variant_index := -1
	tex: texture.Texture2D
	white: texture.Texture2D
	image_pixels: []u32
	environment: assets.Ibl_Environment
	has_environment := false
	defer if has_environment {
		assets.ibl_environment_destroy(&environment)
	}

	tile_renderer: tiled.Tile_Renderer
	camera := cam.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	if !tiled.tile_renderer_init(&tile_renderer, 0) {
		fmt.eprintln("raster-odin: tile renderer setup failed")
		return
	}
	defer tiled.tile_renderer_destroy(&tile_renderer)
	if options.gltf_path != "" {
		loaded_variant_index, load_ok := load_gltf_scene(
			options,
			&submeshes,
			&authored_cam,
			&lights,
			&variant_names,
			&white,
			&tile_renderer,
			&camera,
		)
		if !load_ok {
			return
		}
		variant_index = loaded_variant_index
		loaded_environment, environment_err := assets.load_ibl_environment(render.ENVIRONMENT_PATH)
		if environment_err == .None {
			environment, has_environment = loaded_environment, true
		} else {
			fmt.eprintfln(
				"raster-odin: environment lighting off, could not load %s: %v",
				render.ENVIRONMENT_PATH,
				environment_err,
			)
		}
	} else {
		loaded_mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
		if mesh_err != .None {
			fmt.eprintln(
				"raster-odin: could not load assets/models/clipping_sphere.obj:",
				mesh_err,
			)
			return
		}

		mesh = loaded_mesh
		image, tga_err := assets.load_tga("assets/textures/pbr_base.tga")
		if tga_err != .None {
			fmt.eprintln("raster-odin: could not load assets/textures/pbr_base.tga:", tga_err)
			return
		}

		image_pixels = image.pixels
		loaded_tex, tex_err := texture.init(
			image.width,
			image.height,
			image.pixels,
			.Tiled_4x4,
			.Srgb,
		)
		if tex_err != .None {
			fmt.eprintln("raster-odin: texture setup failed:", tex_err)
			return
		}
		tex = loaded_tex
		if !render.obj_scene_prepare(&tile_renderer, &mesh) {
			fmt.eprintln("raster-odin: shadow map setup failed")
			return
		}
	}
	defer if options.gltf_path != "" {
		gltf.destroy_submeshes(&submeshes)
	}
	defer if options.gltf_path == "" {
		assets.mesh_destroy(&mesh)
		texture.destroy(&tex)
	}
	defer if options.gltf_path != "" {
		texture.destroy(&white)
	}

	defer delete(image_pixels)
	fb, fb_err := memory.framebuffer_init_ex(WIDTH, HEIGHT, true)
	if fb_err != .None {
		fmt.eprintln("raster-odin: framebuffer setup failed:", fb_err)
		return
	}

	defer memory.framebuffer_destroy(&fb)
	scene := App_Scene {
		mesh          = &mesh,
		tex           = &tex,
		submeshes     = &submeshes,
		white         = &white,
		tile_renderer = &tile_renderer,
		environment   = &environment if has_environment else nil,
		use_gltf      = options.gltf_path != "",
		lights        = lights,
		variant_index = variant_index,
	}
	if options.term_mode {
		run_terminal(
			&fb,
			&scene,
			camera,
			options.frame_limit,
			options.fps,
			options.glyphs,
			options.term_protocol,
		)
		return
	}
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintln("sdl3.Init failed:", sdl3.GetError())
		return
	}

	defer sdl3.Quit()
	window: ^sdl3.Window
	renderer: ^sdl3.Renderer
	if !sdl3.CreateWindowAndRenderer("raster-odin", WIDTH, HEIGHT, {}, &window, &renderer) {
		fmt.eprintln("window/renderer creation failed:", sdl3.GetError())
		return
	}

	defer sdl3.DestroyWindow(window)
	defer sdl3.DestroyRenderer(renderer)
	target := sdl3.CreateTexture(renderer, .ARGB8888, .STREAMING, WIDTH, HEIGHT)
	if target == nil {
		fmt.eprintln("texture creation failed:", sdl3.GetError())
		return
	}

	defer sdl3.DestroyTexture(target)
	if !sdl3.SetWindowRelativeMouseMode(window, true) {
		fmt.eprintln("relative mouse mode unavailable:", sdl3.GetError())
	}

	previous_ns := sdl3.GetTicksNS()
	prev_tab := false
	presented := 0
	running := true
	loop_start := sdl3.GetTicksNS()
	title_ns, title_frames := loop_start, 0
	for running {
		if options.frame_limit > 0 && presented >= options.frame_limit {
			break
		}

		event: sdl3.Event
		for sdl3.PollEvent(&event) {
			#partial switch event.type {
			case .QUIT:
				running = false
			case .MOUSE_MOTION:
				camera.yaw += event.motion.xrel * MOUSE_SENSITIVITY
				camera.pitch = clamp(
					camera.pitch - event.motion.yrel * MOUSE_SENSITIVITY,
					-1.5,
					1.5,
				)
			case .KEY_DOWN:
				if !event.key.repeat && event.key.key == sdl3.K_ESCAPE {
					running = false
				}
			}
		}

		now := sdl3.GetTicksNS()
		frame_dt := clamp(f32(f64(now - previous_ns) * 1e-9), 0, MAX_FRAME_DT)
		previous_ns = now
		keys := sdl3.GetKeyboardState(nil)
		forward := vmath.Vec3{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
		right := vmath.Vec3{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
		speed := cam.free_look_movement_speed(camera) * frame_dt
		if keys[int(sdl3.Scancode.W)] {
			camera.position = camera.position + forward * speed
		}
		if keys[int(sdl3.Scancode.S)] {
			camera.position = camera.position - forward * speed
		}
		if keys[int(sdl3.Scancode.D)] {
			camera.position = camera.position + right * speed
		}
		if keys[int(sdl3.Scancode.A)] {
			camera.position = camera.position - right * speed
		}
		if keys[int(sdl3.Scancode.E)] {
			camera.position.y += speed
		}
		if keys[int(sdl3.Scancode.Q)] {
			camera.position.y -= speed
		}

		tab_now := keys[int(sdl3.Scancode.TAB)]
		if tab_now && !prev_tab {
			scene.anim_index = (scene.anim_index + 1) % max(1, scene.anim_count)
			scene.anim_time = 0
		}

		prev_tab = tab_now
		scene.anim_time += frame_dt
		if !render_app_scene(&scene, &fb, camera) {
			fmt.eprintln("raster-odin: render failed")
			return
		}

		tiled.present_tonemap_tiled(&fb, &tile_renderer)
		sdl3.UpdateTexture(target, nil, raw_data(fb.color), WIDTH * 4)
		sdl3.SetRenderDrawColor(renderer, 0x10, 0x10, 0x18, 0xFF)
		sdl3.RenderClear(renderer)
		sdl3.RenderTexture(renderer, target, nil, nil)
		sdl3.RenderPresent(renderer)
		presented += 1
		if now - title_ns >= 1_000_000_000 {
			rate := f64(presented - title_frames) * 1e9 / f64(now - title_ns)
			sdl3.SetWindowTitle(window, fmt.ctprintf("raster-odin — %.0f FPS", rate))
			title_ns, title_frames = now, presented
		}
		free_all(context.temp_allocator)
	}
	fmt.printfln(
		"raster-odin: presented %d frames (%.1f fps)",
		presented,
		f64(presented) * 1e9 / f64(max(1, sdl3.GetTicksNS() - loop_start)),
	)
}
