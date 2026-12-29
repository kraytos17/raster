package main

import "core:fmt"
import "core:hash"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import cameras "src:camera"
import environments "src:environment"
import executors "src:executor"
import "src:framebuffer"
import "src:gltf"
import meshes "src:mesh"
import "src:openness"
import "src:render"
import "src:images"
import "src:term/cells"
import "src:term/iterm2"
import "src:term/kitty"
import sixels "src:term/sixel"
import "src:texture"
import "src:tiled"

// The app's frame path (HDR framebuffer, PBR, tonemap), headless.
@(private)
App_Bench_Scene :: struct {
	use_gltf:     bool,
	mesh:         meshes.Mesh,
	tex:          texture.Texture,
	submeshes:    [dynamic]gltf.Submesh,
	white:        texture.Texture,
	lights:       [dynamic]gltf.Light,
	environment:  environments.Ibl,
	openness:     openness.Volume, // empty unless asked for
	soft_shadows: bool,
	renderer:     tiled.Renderer,
	camera:       cameras.Camera,
}

@(private)
app_scene_load :: proc(scene: ^App_Bench_Scene, path: string, aspect: f32, workers: int) {
	scene.use_gltf = path != "obj"
	scene.soft_shadows = bench_soft_shadows_enabled()
	if !tiled.renderer_init(&scene.renderer, workers) {
		bench_fail("tile renderer setup failed")
	}
	if !scene.use_gltf {
		mesh, mesh_err := meshes.load_obj("assets/models/clipping_sphere.obj")
		image, image_err := images.load_tga("assets/textures/pbr_base.tga")
		if mesh_err != .None || image_err != .None {
			bench_fail("could not load bundled sphere scene")
		}

		defer delete(image.pixels)
		tex, tex_err := texture.init(image.width, image.height, image.pixels, .Tiled_4x4, .Srgb)
		if tex_err != .None {
			bench_fail("texture setup failed")
		}

		scene.mesh, scene.tex = mesh, tex
		if !render.obj_prepare(&scene.renderer, &scene.mesh, scene.soft_shadows) {
			bench_fail("shadow map setup failed")
		}
		scene.camera = {
			position = {0.1, -0.2, 3.5},
			yaw      = 0.07,
			pitch    = 0.03,
		}
		return
	}

	authored: gltf.Authored_Camera
	submeshes, load_err := gltf.load(path, authored_camera = &authored, lights = &scene.lights)
	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if load_err != .None || white_err != .None {
		bench_fail(fmt.tprintf("could not load %s: %v", path, load_err))
	}

	blocking := bench_openness_enabled()
	environment_path := "assets/textures/studio.ibl" if blocking else render.ENVIRONMENT_PATH
	environment, environment_err := environments.load(environment_path)
	if environment_err != .None {
		bench_fail(fmt.tprintf("could not load %s: %v", environment_path, environment_err))
	}
	if blocking {
		scene.openness = openness.build(gltf.solid_meshes(submeshes[:]))
	}

	scene.environment = environment
	scene.submeshes, scene.white = submeshes, white
	if !render.gltf_shadows(
		&scene.renderer,
		&scene.submeshes,
		scene.lights[:],
		scene.soft_shadows,
	) {
		bench_fail("shadow map setup failed")
	}
	if authored.fov_y > 0 {
		scene.camera = cameras.from_forward(
			authored.position,
			authored.forward,
			authored.fov_y,
			authored.near,
			authored.far,
		)
	} else {
		scene.camera = render.frame_gltf(&scene.submeshes, aspect)
	}
}

@(private)
app_scene_destroy :: proc(scene: ^App_Bench_Scene) {
	if scene.use_gltf {
		gltf.destroy(&scene.submeshes)
		texture.destroy(&scene.white)
		environments.destroy_ibl(&scene.environment)
		openness.destroy(&scene.openness)
	} else {
		meshes.destroy(&scene.mesh)
		texture.destroy(&scene.tex)
	}

	delete(scene.lights)
	tiled.renderer_destroy(&scene.renderer)
}

@(private)
app_scene_draw :: proc(
	scene: ^App_Bench_Scene,
	fb: ^framebuffer.Framebuffer,
	anim_time: f32,
	timings: ^render.Frame_Timings,
	reuse_contrast: f32 = 0,
) {
	ok: bool
	if scene.use_gltf {
		_, ok = render.gltf_frame(
			fb,
			{
				submeshes = &scene.submeshes,
				white = &scene.white,
				lights = scene.lights[:],
				renderer = &scene.renderer,
				environment = &scene.environment,
				openness = &scene.openness,
				soft_shadows = scene.soft_shadows,
				variant_index = -1,
				anim_time = anim_time,
				coarse_contrast = bench_coarse_contrast(),
				reuse_contrast = reuse_contrast,
			},
			scene.camera,
			timings,
		)
	} else {
		start := time.tick_now()
		ok = render.obj_frame(fb, &scene.mesh, &scene.tex, &scene.renderer, scene.camera)
		timings.draw_ms = time.duration_milliseconds(time.tick_since(start))
	}
	if !ok {
		bench_fail("frame render failed")
	}
}

@(private)
median :: proc(samples: []f64) -> f64 {
	slice.sort(samples)
	return samples[len(samples) / 2]
}

FRAME_WARMUPS :: 3

// frame <obj|path.glb> [width] [height] [frames] [workers] [dump.tga]
run_frame :: proc(args: []string) {
	if len(args) < 3 {
		bench_usage_error("frame <obj|path.glb> [width] [height] [frames] [workers] [dump.tga]")
	}

	path := args[2]
	width := parse_extent(args, 3, 640)
	height := parse_extent(args, 4, 480)
	frames := parse_extent(args, 5, 60)
	workers := parse_extent(args, 6, 0, 0)

	scene: App_Bench_Scene
	app_scene_load(&scene, path, f32(width) / f32(height), workers)
	defer app_scene_destroy(&scene)
	fb, fb_err := framebuffer.init_ex(width, height, true)
	if fb_err != .None {
		bench_fail("framebuffer setup failed")
	}

	defer framebuffer.destroy(&fb)

	Stage :: enum {
		Total,
		Anim,
		Shadow,
		Draw,
		Transmissive,
		Tonemap,
		Antialias,
	}

	samples: [Stage][]f64
	for &stage in samples {
		stage = make([]f64, frames)
	}
	defer for stage in samples {
		delete(stage)
	}

	// With RASTER_SSAA the frame is drawn at twice the size and averaged down.
	supersample := bench_supersample_enabled()
	samples_fb: framebuffer.Framebuffer
	defer framebuffer.destroy(&samples_fb)
	if supersample && framebuffer.fit_samples(&samples_fb, width, height) != .None {
		bench_fail("supersampling setup failed")
	}

	target := &samples_fb if supersample else &fb
	antialias := bench_antialias_enabled() && !supersample
	image_pixels := fb.color
	for index in 0 ..< frames + FRAME_WARMUPS {
		timings: render.Frame_Timings
		start := time.tick_now()
		app_scene_draw(&scene, target, f32(index) / 60, &timings)
		tonemap_start := time.tick_now()
		if supersample {
			tiled.supersample(target, fb.color, &scene.renderer)
		} else {
			tiled.tonemap(&fb, &scene.renderer)
		}

		tonemap_ms := time.duration_milliseconds(time.tick_since(tonemap_start))
		antialias_start := time.tick_now()
		if antialias {
			pixels, ok := tiled.antialias(&fb, &scene.renderer)
			if !ok {
				bench_fail("anti-aliasing failed")
			}
			image_pixels = pixels
		}
		if index >= FRAME_WARMUPS {
			i := index - FRAME_WARMUPS
			samples[.Total][i] = time.duration_milliseconds(time.tick_since(start))
			samples[.Anim][i] = timings.anim_ms
			samples[.Shadow][i] = timings.shadow_ms
			samples[.Draw][i] = timings.draw_ms
			samples[.Transmissive][i] = timings.transmissive_ms
			samples[.Tonemap][i] = tonemap_ms
			samples[.Antialias][i] = time.duration_milliseconds(time.tick_since(antialias_start))
		}
		free_all(context.temp_allocator)
	}

	total := median(samples[.Total])
	fmt.printf(
		"frame %s %dx%d workers=%d median=%.2f anim=%.2f shadow=%.2f draw=%.2f transmissive=%.2f tonemap=%.2f antialias=%.2f fps=%.1f checksum=%016x\n",
		path,
		width,
		height,
		executors.concurrency(&scene.renderer.state.executor),
		total,
		median(samples[.Anim]),
		median(samples[.Shadow]),
		median(samples[.Draw]),
		median(samples[.Transmissive]),
		median(samples[.Tonemap]),
		median(samples[.Antialias]),
		1000 / total,
		framebuffer.checksum(image_pixels),
	)
	if len(args) > 7 {
		image := images.Image {
			width  = width,
			height = height,
			pixels = image_pixels,
		}
		if images.write_tga(args[7], image) != .None {
			bench_fail("could not write frame dump")
		}
	}
}

@(private = "file")
Present_Encoder :: enum {
	Cells_Quadrant,
	Cells_Half,
	Cells_Braille,
	Kitty,
	Kitty_Shm,
	ITerm2,
	Sixel,
}

// present <obj|path.glb> [cols] [rows] [reps]: full-redraw encode cost of
// one rendered frame for every terminal encoder.
run_present :: proc(args: []string) {
	if len(args) < 3 {
		bench_usage_error("present <obj|path.glb> [cols] [rows] [reps]")
	}

	cols := parse_extent(args, 3, 200)
	rows := parse_extent(args, 4, 50)
	reps := parse_extent(args, 5, 20)
	width, height := cells.render_size(cols, rows, 2)

	scene: App_Bench_Scene
	app_scene_load(&scene, args[2], f32(width) / f32(height), 0)
	defer app_scene_destroy(&scene)

	fb, fb_err := framebuffer.init_ex(width, height, true)
	if fb_err != .None {
		bench_fail("framebuffer setup failed")
	}

	defer framebuffer.destroy(&fb)
	timings: render.Frame_Timings
	app_scene_draw(&scene, &fb, 0, &timings)

	framebuffer.tonemap(&fb)
	pres := cells.init()
	defer cells.destroy(&pres)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	origin_c, origin_r, used_c, used_r := cells.fit(width, height, cols, rows, 2, 1, 1)
	samples := make([]f64, reps)
	defer delete(samples)

	fmt.printf("present %s grid=%dx%d render=%dx%d\n", args[2], cols, rows, width, height)
	executor := &scene.renderer.state.executor
	shm: kitty.Shm
	defer kitty.shm_destroy(&shm)

	sixel := sixels.init()
	defer sixels.destroy(sixel)
	for encoder in Present_Encoder {
		for i in 0 ..< reps {
			cells.reset(&pres)
			strings.builder_reset(&builder)
			start := time.tick_now()
			switch encoder {
			case .Cells_Quadrant:
				cells.encode(&pres, &fb, cols, rows, 2, .Quadrant, &builder, executor)
			case .Cells_Half:
				cells.encode(&pres, &fb, cols, rows, 2, .Half, &builder, executor)
			case .Cells_Braille:
				cells.encode(&pres, &fb, cols, rows, 2, .Braille, &builder, executor)
			case .Kitty:
				png, ok := framebuffer.encode_png(&fb, width, height)
				if !ok {
					bench_fail("png encode failed")
				}
				kitty.encode_frame(
					&builder,
					png[:],
					1,
					width,
					height,
					used_c,
					used_r,
					origin_c,
					origin_r,
				)
				delete(png)
			case .Kitty_Shm:
				if !kitty.shm_encode_frame(
					&builder,
					&shm,
					fb.color,
					width,
					height,
					used_c,
					used_r,
					origin_c,
					origin_r,
				) {
					bench_fail("shared memory encode failed")
				}
			case .ITerm2:
				png, ok := framebuffer.encode_png(&fb, width, height)
				if !ok {
					bench_fail("png encode failed")
				}

				iterm2.encode_frame(&builder, png[:], used_c, used_r, origin_c, origin_r)
				delete(png)
			case .Sixel:
				if !sixels.encode_frame(&builder, &fb, width, height, sixel, executor) {
					bench_fail("sixel encode failed")
				}
			}

			samples[i] = time.duration_milliseconds(time.tick_since(start))
			free_all(context.temp_allocator)
		}
		fmt.printf(
			"present %v: median %.3f ms, %d bytes, checksum=%016x\n",
			encoder,
			median(samples),
			strings.builder_len(builder),
			hash.fnv64a(builder.buf[:]),
		)
	}
}

// compare <a.tga> <b.tga>: visual-difference metrics over RGB.
run_compare :: proc(args: []string) {
	if len(args) < 4 {
		bench_usage_error("compare <a.tga> <b.tga>")
	}

	a, a_err := images.load_tga(args[2])
	b, b_err := images.load_tga(args[3])
	if a_err != .None || b_err != .None {
		bench_fail("could not load compare inputs")
	}

	defer delete(a.pixels)
	defer delete(b.pixels)
	if a.width != b.width || a.height != b.height {
		bench_fail("compare inputs differ in size")
	}

	squared: f64
	max_diff, over2 := 0, 0
	for pixel, i in a.pixels {
		worst := 0
		for shift := u32(0); shift < 24; shift += 8 {
			diff := abs(int((pixel >> shift) & 0xFF) - int((b.pixels[i] >> shift) & 0xFF))
			worst = max(worst, diff)
			squared += f64(diff * diff)
		}

		max_diff = max(max_diff, worst)
		if worst > 2 {
			over2 += 1
		}
	}

	mse := squared / f64(len(a.pixels) * 3)
	psnr := "inf" if mse == 0 else fmt.tprintf("%.2f", 10 * math.log10(255 * 255 / mse))
	fmt.printf(
		"psnr=%s max_diff=%d over2=%.4f%%\n",
		psnr,
		max_diff,
		100 * f64(over2) / f64(len(a.pixels)),
	)
}
