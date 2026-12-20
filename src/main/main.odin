package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "src:assets"
import "src:memory"
import "src:render"
import "src:terminal"
import "src:vmath"
import "vendor:sdl3"

WIDTH :: 640
HEIGHT :: 480
MOUSE_SENSITIVITY :: 0.0025
MAX_FRAME_DT :: 0.25

App_Scene :: struct {
	mesh:          ^assets.Mesh,
	tex:           ^memory.Texture2D,
	submeshes:     ^[dynamic]assets.Gltf_Submesh,
	white:         ^memory.Texture2D,
	tile_renderer: ^render.Tile_Renderer,
	shadow:        ^render.Shadow_Map,
	prepared:      ^[dynamic]render.Prepared_Triangle,
	use_gltf:      bool,
	anim_time:     f32,
	anim_index:    int,
	anim_count:    int,
	lights:        [dynamic]assets.Gltf_Light,
}

bind_gltf_submesh_textures :: proc(
	sub: ^assets.Gltf_Submesh,
	textures: ^render.Pbr_Scene_Textures,
	white: ^memory.Texture2D,
	lights: []assets.Gltf_Light,
) {
	textures.lights = lights
	if sub.material.has_base_color_texture {
		textures.base = &sub.material.base_color_texture
	} else {
		textures.base = white
	}
	if sub.material.has_metallic_roughness_texture {
		textures.metallic_roughness = &sub.material.metallic_roughness_texture
	}
	if sub.material.has_normal_map_texture {
		textures.normal_map = &sub.material.normal_map_texture
	}
	if sub.material.has_emissive_texture {
		textures.emissive = &sub.material.emissive_texture
	}
	if sub.material.has_occlusion_texture {
		textures.occlusion = &sub.material.occlusion_texture
	}
	if sub.material.has_clearcoat_texture {
		textures.clearcoat = &sub.material.clearcoat_texture
	}
	if sub.material.has_clearcoat_roughness_texture {
		textures.clearcoat_roughness = &sub.material.clearcoat_roughness_texture
	}
	if sub.material.has_specular_texture {
		textures.specular = &sub.material.specular_texture
	}
	if sub.material.has_specular_color_texture {
		textures.specular_color = &sub.material.specular_color_texture
	}
	if sub.material.has_sheen_color_texture {
		textures.sheen_color = &sub.material.sheen_color_texture
	}
	if sub.material.has_sheen_roughness_texture {
		textures.sheen_roughness = &sub.material.sheen_roughness_texture
	}
	if sub.material.has_anisotropy_texture {
		textures.anisotropy = &sub.material.anisotropy_texture
	}
	if sub.material.has_iridescence_texture {
		textures.iridescence = &sub.material.iridescence_texture
	}
	if sub.material.has_iridescence_thickness_texture {
		textures.iridescence_thickness = &sub.material.iridescence_thickness_texture
	}
	if sub.material.has_transmission_texture {
		textures.transmission_factor = &sub.material.transmission_texture
	}
	if sub.material.has_environment {
		textures.environment = &sub.material.environment
	}
}

render_app_scene :: proc(
	scene: ^App_Scene,
	fb: ^memory.Framebuffer,
	camera: render.FREE_LOOK_CAMERA,
) -> bool {
	if scene.use_gltf {
		animated := false
		scene.anim_count = 0
		for i in 0 ..< len(scene.submeshes^) {
			sub := &scene.submeshes^[i]
			assets.gltf_apply_animation(sub, scene.anim_time, scene.anim_index)
			if sub.skin_rig != nil {
				scene.anim_count = max(scene.anim_count, len(sub.skin_rig.anims))
				if sub.skin_rig.has_anim {
					animated = true
				}
			}
		}

		sun_toward, _, _ := render.authored_sun(scene.lights[:])
		if animated &&
		   !render.render_shadow_map_tiled_multi(
				   &scene.tile_renderer.state,
				   render.scene_light_view_projection(sun_toward),
				   scene.submeshes,
			   ) {
			return false
		}

		cleared := false
		has_transmissive := false
		for i in 0 ..< len(scene.submeshes^) {
			if scene.submeshes^[i].material.factors.transmission > 0 {
				has_transmissive = true
				break
			}
		}
		for pass in 0 ..< 2 {
			for i in 0 ..< len(scene.submeshes^) {
				sub := &scene.submeshes^[i]
				if has_transmissive && sub.material.factors.transmission > 0 {
					continue
				}

				is_blend := sub.material.factors.alpha_mode == .Blend
				if (pass == 1) != is_blend {
					continue
				}

				textures := render.Pbr_Scene_Textures{}
				bind_gltf_submesh_textures(sub, &textures, scene.white, scene.lights[:])
				if !render.render_scene_tiled(
					fb,
					&sub.mesh,
					&textures,
					sub.material.factors,
					camera,
					&scene.tile_renderer.state,
					true,
					.Pbr,
					nil,
					nil,
					{},
					!cleared,
					true,
				) {
					return false
				}
				cleared = true
			}
		}
		if has_transmissive {
			trans_tex, trans_ok := render.make_transmission_texture(fb)
			if trans_ok {
				defer memory.texture_destroy(&trans_tex)
			}

			prepared_scratch: [dynamic]render.Prepared_Triangle
			defer delete(prepared_scratch)
			for i in 0 ..< len(scene.submeshes^) {
				sub := &scene.submeshes^[i]
				if sub.material.factors.transmission <= 0 {
					continue
				}

				textures := render.Pbr_Scene_Textures{}
				bind_gltf_submesh_textures(sub, &textures, scene.white, scene.lights[:])
				if trans_ok {
					textures.transmission = &trans_tex
				}
				if !render.render_scene_pbr(
					fb,
					&sub.mesh,
					&textures,
					sub.material.factors,
					camera,
					nil,
					&prepared_scratch,
					false,
					.Pbr,
					nil,
					nil,
					{},
					false,
				) {
					return false
				}
			}
		}
		return true
	}
	return render.render_scene_diffuse(
		fb,
		scene.mesh,
		scene.tex,
		camera,
		scene.shadow,
		scene.prepared,
		true,
	)
}

framed_camera_from_bounds :: proc(
	mins, maxs: vmath.Vec3f,
	aspect: f32,
) -> render.FREE_LOOK_CAMERA {
	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(render.SCENE_FOV_Y / 2))
	tan_half_x := tan_half_y * aspect
	xs := [2]f32{mins.x, maxs.x}
	ys := [2]f32{mins.y, maxs.y}
	zs := [2]f32{mins.z, maxs.z}
	dist: f32 = 0.01
	for corner_x in xs {
		for corner_y in ys {
			for corner_z in zs {
				dx := abs(corner_x - center.x)
				dy := abs(corner_y - center.y)
				dz := corner_z - center.z
				need := max(dz + dx / (0.85 * tan_half_x), dz + dy / (0.85 * tan_half_y))
				dist = max(dist, need)
			}
		}
	}
	return {position = {center.x, center.y, center.z + dist}, focus = center, has_focus = true}
}

gltf_framed_camera :: proc(mesh: ^assets.Mesh, aspect: f32) -> render.FREE_LOOK_CAMERA {
	mins := mesh.positions[0]
	maxs := mins
	for position in mesh.positions {
		mins.x = min(mins.x, position.x)
		mins.y = min(mins.y, position.y)
		mins.z = min(mins.z, position.z)
		maxs.x = max(maxs.x, position.x)
		maxs.y = max(maxs.y, position.y)
		maxs.z = max(maxs.z, position.z)
	}
	return framed_camera_from_bounds(mins, maxs, aspect)
}

gltf_scene_framed_camera :: proc(
	submeshes: ^[dynamic]assets.Gltf_Submesh,
	aspect: f32,
) -> render.FREE_LOOK_CAMERA {
	mins := submeshes[0].mesh.positions[0]
	maxs := mins
	for i in 0 ..< len(submeshes^) {
		for position in submeshes^[i].mesh.positions {
			mins.x = min(mins.x, position.x)
			mins.y = min(mins.y, position.y)
			mins.z = min(mins.z, position.z)
			maxs.x = max(maxs.x, position.x)
			maxs.y = max(maxs.y, position.y)
			maxs.z = max(maxs.z, position.z)
		}
	}
	return framed_camera_from_bounds(mins, maxs, aspect)
}

main :: proc() {
	frame_limit := 0
	term_mode := false
	gltf_path := ""
	gltf_missing := false
	glyphs := terminal.Glyph_Mode.Quadrant
	glyphs_invalid := false
	term_protocol := ""
	term_protocol_missing := false
	args := os.args[1:]
	for index := 0; index < len(args); index += 1 {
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
		return
	}
	if glyphs_invalid {
		fmt.eprintln("raster-odin: --glyphs requires 'quad', 'half', or 'braille'")
		return
	}
	if term_protocol_missing {
		fmt.eprintln("raster-odin: --term-protocol requires a value")
		return
	}

	mesh: assets.Mesh
	submeshes: [dynamic]assets.Gltf_Submesh
	authored_cam: assets.Gltf_Authored_Camera
	lights: [dynamic]assets.Gltf_Light
	defer delete(lights)

	tex: memory.Texture2D
	white: memory.Texture2D
	image_pixels: []u32
	tile_renderer: render.Tile_Renderer
	camera := render.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	if gltf_path != "" {
		loaded_subs, load_err := assets.load_gltf(
			gltf_path,
			authored_camera = &authored_cam,
			lights = &lights,
		)
		if load_err != .None {
			fmt.eprintln(fmt.tprintf("raster-odin: could not load %s: %v", gltf_path, load_err))
			return
		}

		submeshes = loaded_subs
		white_tex, white_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
		if white_err != .None {
			fmt.eprintln("raster-odin: texture setup failed:", white_err)
			return
		}

		white = white_tex
		if !render.tile_renderer_init(&tile_renderer, 4) {
			fmt.eprintln("raster-odin: tile renderer setup failed")
			return
		}

		initial_sun_toward, _, _ := render.authored_sun(lights[:])
		if !render.render_shadow_map_tiled_multi(
			&tile_renderer.state,
			render.scene_light_view_projection(initial_sun_toward),
			&submeshes,
		) {
			fmt.eprintln("raster-odin: shadow map setup failed")
			return
		}
		if authored_cam.fov_y > 0 {
			camera = render.free_look_camera_from_forward(
				authored_cam.position,
				authored_cam.forward,
				authored_cam.fov_y,
				authored_cam.near,
				authored_cam.far,
			)
		} else {
			camera = gltf_scene_framed_camera(&submeshes, f32(WIDTH) / f32(HEIGHT))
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
		loaded_tex, tex_err := memory.texture_init(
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
	}
	defer if gltf_path != "" {
		assets.gltf_submeshes_destroy(&submeshes)
		render.tile_renderer_destroy(&tile_renderer)
	}
	defer if gltf_path == "" {
		assets.mesh_destroy(&mesh)
		memory.texture_destroy(&tex)
	}
	defer if gltf_path != "" {
		memory.texture_destroy(&white)
	}

	defer delete(image_pixels)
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
	scene := App_Scene {
		mesh          = &mesh,
		tex           = &tex,
		submeshes     = &submeshes,
		white         = &white,
		tile_renderer = &tile_renderer,
		shadow        = &shadow,
		prepared      = &prepared,
		use_gltf      = gltf_path != "",
		lights        = lights,
	}
	if term_mode {
		run_terminal(&fb, &scene, camera, frame_limit, glyphs, term_protocol)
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
		speed := render.free_look_movement_speed(camera) * frame_dt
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
