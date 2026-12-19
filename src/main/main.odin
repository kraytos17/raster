package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "src:assets"
import "src:memory"
import "src:render"
import "src:vmath"
import "vendor:sdl3"

WIDTH :: 640
HEIGHT :: 480
MOUSE_SENSITIVITY :: 0.0025
VERTICAL_SPEED :: 2.0
MAX_FRAME_DT :: 0.25

main :: proc() {
	frame_limit := 0
	term_mode := false
	args := os.args[1:]
	for index := 0; index < len(args); index += 1 {
		if args[index] == "--terminal" {
			term_mode = true
		}
		if args[index] == "--frames" && index + 1 < len(args) {
			if parsed, ok := strconv.parse_int(args[index + 1]); ok {
				frame_limit = parsed
			}
			index += 1
		}
	}

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		fmt.eprintln("raster-odin: could not load assets/models/clipping_sphere.obj:", mesh_err)
		return
	}

	defer assets.mesh_destroy(&mesh)
	image, tga_err := assets.load_tga("assets/textures/pbr_base.tga")
	if tga_err != .None {
		fmt.eprintln("raster-odin: could not load assets/textures/pbr_base.tga:", tga_err)
		return
	}

	defer delete(image.pixels)
	tex, tex_err := memory.texture_init(image.width, image.height, image.pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		fmt.eprintln("raster-odin: texture setup failed:", tex_err)
		return
	}

	defer memory.texture_destroy(&tex)
	fb, fb_err := memory.framebuffer_init_ex(WIDTH, HEIGHT, true)
	if fb_err != .None {
		fmt.eprintln("raster-odin: framebuffer setup failed:", fb_err)
		return
	}

	defer memory.framebuffer_destroy(&fb)
	shadow := render.shadow_map_init()
	defer render.shadow_map_destroy(&shadow)

	prepared: [dynamic]render.Prepared_Triangle
	defer delete(prepared)
	if term_mode {
		run_terminal(&fb, &mesh, &tex, &shadow, &prepared, frame_limit)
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

	camera := render.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}

	previous_ns := sdl3.GetTicksNS()
	presented := 0
	running := true
	for running {
		if frame_limit > 0 && presented >= frame_limit {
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
		forward := vmath.Vec3f{math.sin(camera.yaw), 0, -math.cos(camera.yaw)}
		right := vmath.Vec3f{math.cos(camera.yaw), 0, math.sin(camera.yaw)}
		speed := render.free_look_movement_speed(camera.position) * frame_dt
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
			camera.position.y += VERTICAL_SPEED * frame_dt
		}
		if keys[int(sdl3.Scancode.Q)] {
			camera.position.y -= VERTICAL_SPEED * frame_dt
		}
		if !render.render_scene_diffuse(&fb, &mesh, &tex, camera, &shadow, &prepared, true) {
			fmt.eprintln("raster-odin: render failed")
			return
		}

		memory.present_tonemap(&fb)
		sdl3.UpdateTexture(target, nil, raw_data(fb.color), WIDTH * 4)
		sdl3.SetRenderDrawColor(renderer, 0x10, 0x10, 0x18, 0xFF)
		sdl3.RenderClear(renderer)
		sdl3.RenderTexture(renderer, target, nil, nil)
		sdl3.RenderPresent(renderer)
		presented += 1
	}
	fmt.println("raster-odin: presented", presented, "frames")
}
