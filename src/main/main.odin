package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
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
MIN_EXTENT :: 32
MAX_EXTENT :: 8192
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
	soft_shadows:  bool,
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

@(private)
Cli_Options :: struct {
	term_mode:     bool,
	gltf_path:     string,
	variant_arg:   string,
	glyphs:        presenter.Glyph_Mode,
	term_protocol: string,
	frame_limit:   int,
	fps:           int, // terminal frame cap, 0 = uncapped
	width, height: int, // window size
	fixed_size:    bool, // never render below the output size
	no_antialias:  bool, // leave edges jagged
	hard_shadows:  bool, // single-sample shadows on a fixed-size map
	supersample:   bool, // four samples per pixel while the view is still
}

// Parses "WIDTHxHEIGHT" with both within MIN_EXTENT..=MAX_EXTENT.
@(private)
parse_size_arg :: proc(arg: string) -> (width, height: int, ok: bool) {
	separator := strings.index_byte(arg, 'x')
	if separator < 0 {
		return 0, 0, false
	}

	width = strconv.parse_int(arg[:separator], 10) or_return
	height = strconv.parse_int(arg[separator + 1:], 10) or_return
	ok = min(width, height) >= MIN_EXTENT && max(width, height) <= MAX_EXTENT
	return width, height, ok
}

@(private)
parse_cli_args :: proc(args: []string) -> (Cli_Options, bool) {
	options := Cli_Options {
		glyphs = .Quadrant,
		fps    = DEFAULT_FPS,
		width  = WIDTH,
		height = HEIGHT,
	}
	gltf_missing, variant_missing, glyphs_invalid: bool
	term_protocol_missing, fps_invalid, size_invalid: bool
	for index := 0; index < len(args); index += 1 {
		if args[index] == "--fps" {
			parsed, ok := -1, false
			if index + 1 < len(args) {
				parsed, ok = strconv.parse_int(args[index + 1])
				index += 1
			}
			if ok && parsed >= 0 {
				options.fps = parsed
			} else {
				fps_invalid = true
			}
		}
		if args[index] == "--size" {
			size_invalid = true
			if index + 1 < len(args) {
				if w, h, ok := parse_size_arg(args[index + 1]); ok {
					options.width, options.height, size_invalid = w, h, false
				}
				index += 1
			}
		}
		if args[index] == "--fixed-resolution" {
			options.fixed_size = true
		}
		if args[index] == "--no-antialias" {
			options.no_antialias = true
		}
		if args[index] == "--hard-shadows" {
			options.hard_shadows = true
		}
		if args[index] == "--supersample" {
			options.supersample = true
		}
		if args[index] == "--terminal" {
			options.term_mode = true
		}
		if args[index] == "--gltf" {
			if index + 1 < len(args) {
				options.gltf_path = args[index + 1]
				index += 1
			} else {
				gltf_missing = true
			}
		}
		if args[index] == "--variant" {
			if index + 1 < len(args) {
				options.variant_arg = args[index + 1]
				index += 1
			} else {
				variant_missing = true
			}
		}
		if args[index] == "--glyphs" {
			if index + 1 < len(args) && args[index + 1] == "half" {
				options.glyphs = .Half
			} else if index + 1 < len(args) && args[index + 1] == "quad" {
				options.glyphs = .Quadrant
			} else if index + 1 < len(args) && args[index + 1] == "braille" {
				options.glyphs = .Braille
			} else {
				glyphs_invalid = true
			}
			if index + 1 < len(args) {
				index += 1
			}
		}
		if args[index] == "--term-protocol" {
			if index + 1 < len(args) {
				options.term_protocol = args[index + 1]
				index += 1
			} else {
				term_protocol_missing = true
			}
		}
		if args[index] == "--frames" && index + 1 < len(args) {
			if parsed, ok := strconv.parse_int(args[index + 1]); ok {
				options.frame_limit = parsed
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
	if size_invalid {
		fmt.eprintfln(
			"raster-odin: --size requires WIDTHxHEIGHT, each %d to %d",
			MIN_EXTENT,
			MAX_EXTENT,
		)
		return {}, false
	}
	return options, true
}

// Everything the app loads before drawing, for either scene kind.
@(private)
App_Assets :: struct {
	mesh:            assets.Mesh,
	submeshes:       [dynamic]gltf.Submesh,
	authored_cam:    gltf.Authored_Camera,
	lights:          [dynamic]gltf.Light,
	variant_names:   [dynamic]string,
	variant_index:   int,
	tex:             texture.Texture2D,
	white:           texture.Texture2D,
	environment:     assets.Ibl_Environment,
	has_environment: bool,
}

// Loads the glTF scene of `options`, or the default OBJ scene. On failure the
// message is printed and `loaded` holds what app_assets_destroy frees.
@(private)
load_app_assets :: proc(
	options: Cli_Options,
	loaded: ^App_Assets,
	renderer: ^tiled.Tile_Renderer,
	camera: ^cam.FREE_LOOK_CAMERA,
) -> bool {
	loaded.variant_index = -1
	if options.gltf_path != "" {
		load_gltf_scene(options, loaded, renderer, camera) or_return
		environment, environment_err := assets.load_ibl_environment(render.ENVIRONMENT_PATH)
		if environment_err == .None {
			loaded.environment, loaded.has_environment = environment, true
		} else {
			fmt.eprintfln(
				"raster-odin: environment lighting off, could not load %s: %v",
				render.ENVIRONMENT_PATH,
				environment_err,
			)
		}
		return true
	}

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		fmt.eprintln("raster-odin: could not load assets/models/clipping_sphere.obj:", mesh_err)
		return false
	}

	loaded.mesh = mesh
	image, tga_err := assets.load_tga("assets/textures/pbr_base.tga")
	if tga_err != .None {
		fmt.eprintln("raster-odin: could not load assets/textures/pbr_base.tga:", tga_err)
		return false
	}

	defer delete(image.pixels)
	tex, tex_err := texture.init(image.width, image.height, image.pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		fmt.eprintln("raster-odin: texture setup failed:", tex_err)
		return false
	}

	loaded.tex = tex
	if !render.obj_scene_prepare(renderer, &loaded.mesh, !options.hard_shadows) {
		fmt.eprintln("raster-odin: shadow map setup failed")
		return false
	}
	return true
}

@(private)
app_assets_destroy :: proc(loaded: ^App_Assets) {
	gltf.destroy_submeshes(&loaded.submeshes)
	assets.mesh_destroy(&loaded.mesh)
	texture.destroy(&loaded.tex)
	texture.destroy(&loaded.white)
	if loaded.has_environment {
		assets.ibl_environment_destroy(&loaded.environment)
	}
	for name in loaded.variant_names {
		delete(name)
	}

	delete(loaded.variant_names)
	delete(loaded.lights)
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

@(private)
load_gltf_scene :: proc(
	options: Cli_Options,
	loaded: ^App_Assets,
	renderer: ^tiled.Tile_Renderer,
	camera: ^cam.FREE_LOOK_CAMERA,
) -> bool {
	submeshes, load_err := gltf.load(
		options.gltf_path,
		authored_camera = &loaded.authored_cam,
		lights = &loaded.lights,
		variant_names = &loaded.variant_names,
	)
	if load_err != .None {
		fmt.eprintln(
			fmt.tprintf("raster-odin: could not load %s: %v", options.gltf_path, load_err),
		)
		return false
	}

	loaded.submeshes = submeshes
	if options.variant_arg != "" {
		resolved_index, resolve_result := resolve_variant_arg(
			options.variant_arg,
			loaded.variant_names[:],
		)
		switch resolve_result {
		case .Index_Out_Of_Range:
			fmt.eprintln(
				fmt.tprintf("raster-odin: variant index out of range: %s", options.variant_arg),
			)
			return false
		case .Unknown_Name:
			fmt.eprintln(fmt.tprintf("raster-odin: unknown variant: %s", options.variant_arg))
			return false
		case .Ok:
			loaded.variant_index = resolved_index
		}
	}

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if white_err != .None {
		fmt.eprintln("raster-odin: texture setup failed:", white_err)
		return false
	}

	loaded.white = white
	soft := !options.hard_shadows
	if !render.gltf_scene_shadows(renderer, &loaded.submeshes, loaded.lights[:], soft) {
		fmt.eprintln("raster-odin: shadow map setup failed")
		return false
	}
	if loaded.authored_cam.fov_y > 0 {
		camera^ = cam.free_look_camera_from_forward(
			loaded.authored_cam.position,
			loaded.authored_cam.forward,
			loaded.authored_cam.fov_y,
			loaded.authored_cam.near,
			loaded.authored_cam.far,
		)
	} else {
		camera^ = render.gltf_scene_framed_camera(
			&loaded.submeshes,
			f32(options.width) / f32(options.height),
		)
	}
	return true
}

// The SDL window: free-look input, adaptive resolution and presentation.
@(private)
run_window :: proc(
	fb: ^memory.Framebuffer,
	scene: ^App_Scene,
	initial_camera: cam.FREE_LOOK_CAMERA,
	options: Cli_Options,
) {
	camera := initial_camera
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintln("sdl3.Init failed:", sdl3.GetError())
		return
	}

	defer sdl3.Quit()
	window: ^sdl3.Window
	renderer: ^sdl3.Renderer
	if !sdl3.CreateWindowAndRenderer(
		"raster-odin",
		i32(options.width),
		i32(options.height),
		{.RESIZABLE},
		&window,
		&renderer,
	) {
		fmt.eprintln("window/renderer creation failed:", sdl3.GetError())
		return
	}

	defer sdl3.DestroyWindow(window)
	defer sdl3.DestroyRenderer(renderer)

	target: ^sdl3.Texture // sized to the rendered frame
	target_size: [2]int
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
	scaler := render.resolution_scaler_init(render.RESOLUTION_MAX_FPS, !options.fixed_size)
	moved_ns, drawn_camera := loop_start, camera
	lowest := [2]int{fb.width, fb.height}
	samples_fb: memory.Framebuffer
	defer memory.framebuffer_destroy(&samples_fb)

	supersampled_frames := 0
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
		window_width, window_height: i32
		if sdl3.GetWindowSizeInPixels(window, &window_width, &window_height) &&
		   min(window_width, window_height) > 0 &&
		   (int(window_width) != fb.width || int(window_height) != fb.height) {
			resize_err := memory.framebuffer_resize(fb, int(window_width), int(window_height))
			if resize_err != .None {
				fmt.eprintln("raster-odin: framebuffer resize failed:", resize_err)
				return
			}
			scaler.sample_count = 0
		}
		if camera != drawn_camera {
			moved_ns, drawn_camera = now, camera
		}

		still := scene.anim_count == 0 && now - moved_ns >= u64(render.RESOLUTION_STILL_DELAY)
		width, height := render.resolution_scaler_extent(&scaler, fb.width, fb.height, still)
		frame := memory.framebuffer_view(fb, width, height)
		if width * height < lowest.x * lowest.y {
			lowest = {width, height}
		}
		if target_size != {width, height} {
			sdl3.DestroyTexture(target)
			target = sdl3.CreateTexture(renderer, .ARGB8888, .STREAMING, i32(width), i32(height))
			if target == nil {
				fmt.eprintln("texture creation failed:", sdl3.GetError())
				return
			}

			sdl3.SetTextureScaleMode(target, .LINEAR)
			target_size = {width, height}
		}

		supersample :=
			options.supersample && still && width * height <= memory.SUPERSAMPLE_MAX_PIXELS
		// Presenting is left out of the cost: it can block on the display.
		draw_start := sdl3.GetTicksNS()
		antialias := !options.no_antialias
		if !draw_view(scene, &frame, &samples_fb, camera, supersample, antialias) {
			return
		}
		if supersample {
			supersampled_frames += 1
		}

		sdl3.UpdateTexture(target, nil, raw_data(frame.color), i32(width * 4))
		if !still {
			cost_ms := f64(sdl3.GetTicksNS() - draw_start) * 1e-6
			render.resolution_scaler_record(&scaler, cost_ms)
		}

		sdl3.SetRenderDrawColor(renderer, 0x10, 0x10, 0x18, 0xFF)
		sdl3.RenderClear(renderer)
		sdl3.RenderTexture(renderer, target, nil, nil)
		sdl3.RenderPresent(renderer)
		presented += 1
		if now - title_ns >= 1_000_000_000 {
			rate := f64(presented - title_frames) * 1e9 / f64(now - title_ns)
			sdl3.SetWindowTitle(
				window,
				fmt.ctprintf("raster-odin — %.0f FPS, %dx%d", rate, width, height),
			)
			title_ns, title_frames = now, presented
		}
		free_all(context.temp_allocator)
	}

	fmt.printfln(
		"raster-odin: presented %d frames (%.1f fps), lowest render size %dx%d",
		presented,
		f64(presented) * 1e9 / f64(max(1, sdl3.GetTicksNS() - loop_start)),
		lowest.x,
		lowest.y,
	)
	if options.supersample {
		fmt.printfln("raster-odin: %d frames supersampled", supersampled_frames)
	}
}

main :: proc() {
	options, args_ok := parse_cli_args(os.args[1:])
	if !args_ok {
		return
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
		return
	}

	defer tiled.tile_renderer_destroy(&tile_renderer)
	if !load_app_assets(options, &loaded, &tile_renderer, &camera) {
		return
	}

	fb, fb_err := memory.framebuffer_init_ex(options.width, options.height, true)
	if fb_err != .None {
		fmt.eprintln("raster-odin: framebuffer setup failed:", fb_err)
		return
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
		run_terminal(&fb, &scene, camera, options)
		return
	}
	run_window(&fb, &scene, camera, options)
}
