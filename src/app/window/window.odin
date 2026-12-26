package window

import "core:fmt"
import "core:math"
import "src:app/cli"
import "src:app/desktop"
import scenes "src:app/scene"
import cameras "src:camera"
import "src:framebuffer"
import "src:resolution"
import "src:vmath"
import "vendor:sdl3"

// The SDL window: free-look input, adaptive resolution and presentation. False,
// with the reason printed, when it stopped because of a failure.
run :: proc(
	fb: ^framebuffer.Framebuffer,
	scene: ^scenes.Scene,
	initial_camera: cameras.Camera,
	options: cli.Options,
) -> bool {
	camera := initial_camera
	desktop.prepare()
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintln("sdl3.Init failed:", sdl3.GetError())
		return false
	}

	defer sdl3.Quit()
	window: ^sdl3.Window
	renderer: ^sdl3.Renderer
	if !sdl3.CreateWindowAndRenderer(
		"raster-odin",
		i32(options.width),
		i32(options.height),
		{.RESIZABLE, .HIGH_PIXEL_DENSITY},
		&window,
		&renderer,
	) {
		fmt.eprintln("window/renderer creation failed:", sdl3.GetError())
		return false
	}

	defer sdl3.DestroyWindow(window)
	defer sdl3.DestroyRenderer(renderer)
	desktop.set_icon(window)
	sdl3.SetWindowMinimumSize(window, desktop.MIN_WIDTH, desktop.MIN_HEIGHT)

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
	scaler := resolution.init(resolution.MAX_FPS, !options.fixed_size)
	moved_ns, drawn_camera := loop_start, camera
	lowest := [2]int{fb.width, fb.height}
	samples_fb: framebuffer.Framebuffer
	defer framebuffer.destroy(&samples_fb)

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
		frame_dt := clamp(f32(f64(now - previous_ns) * 1e-9), 0, scenes.MAX_FRAME_DT)
		previous_ns = now
		keys := sdl3.GetKeyboardState(nil)
		forward := vmath.Vec3{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
		right := vmath.Vec3{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
		speed := cameras.movement_speed(camera) * frame_dt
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
			resize_err := framebuffer.set_size(fb, int(window_width), int(window_height))
			if resize_err != .None {
				fmt.eprintln("raster-odin: framebuffer resize failed:", resize_err)
				return false
			}
			scaler.sample_count = 0
		}
		if camera != drawn_camera {
			moved_ns, drawn_camera = now, camera
		}

		still := scene.anim_count == 0 && now - moved_ns >= u64(resolution.STILL_DELAY)
		width, height := resolution.extent(&scaler, fb.width, fb.height, still)
		frame := framebuffer.view(fb, width, height)
		// The first frame sets it: the framebuffer may have started smaller.
		if presented == 0 || width * height < lowest.x * lowest.y {
			lowest = {width, height}
		}
		if target_size != {width, height} {
			sdl3.DestroyTexture(target)
			target = sdl3.CreateTexture(renderer, .ARGB8888, .STREAMING, i32(width), i32(height))
			if target == nil {
				fmt.eprintln("texture creation failed:", sdl3.GetError())
				return false
			}

			sdl3.SetTextureScaleMode(target, .LINEAR)
			target_size = {width, height}
		}

		supersample :=
			options.supersample && still && width * height <= framebuffer.SUPERSAMPLE_MAX_PIXELS
		// Presenting is left out of the cost: it can block on the display.
		draw_start := sdl3.GetTicksNS()
		antialias := !options.no_antialias
		failure := scenes.draw(scene, &frame, &samples_fb, camera, supersample, antialias)
		if failure.what != "" {
			scenes.report(failure)
			return false
		}
		if supersample {
			supersampled_frames += 1
		}

		sdl3.UpdateTexture(target, nil, raw_data(frame.color), i32(width * 4))
		if !still {
			cost_ms := f64(sdl3.GetTicksNS() - draw_start) * 1e-6
			resolution.record(&scaler, cost_ms)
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
	return true
}
