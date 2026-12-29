package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:time"
import cameras "src:camera"
import "src:framebuffer"
import "src:gltf"
import materials "src:material"
import meshes "src:mesh"
import "src:render"
import "src:render/anchor"
import "src:shade"
import shadows "src:shadow"
import "src:images"
import "src:texture"
import "src:tiled"

run_gltf :: proc(args: []string) {
	if len(args) < 1 {
		bench_usage_error("gltf path required")
	}

	path := args[0]
	submeshes, load_err := gltf.load(path)
	if load_err != .None {
		bench_fail(fmt.tprintf("gltf load failed: %v", load_err))
	}

	defer gltf.destroy(&submeshes)
	total_vertices := 0
	total_triangles := 0
	for i in 0 ..< len(submeshes) {
		total_vertices += len(submeshes[i].mesh.positions)
		total_triangles += len(submeshes[i].mesh.indices) / 3
	}

	first_material := submeshes[0].material
	fmt.printf(
		"gltf %s: %d vertices, %d triangles, %d submeshes, base=(%.3f %.3f %.3f) metallic=%.3f roughness=%.3f textured=%s\n",
		path,
		total_vertices,
		total_triangles,
		len(submeshes),
		first_material.factors.base_color.x,
		first_material.factors.base_color.y,
		first_material.factors.base_color.z,
		first_material.factors.metallic,
		first_material.factors.perceptual_roughness,
		"yes" if .Base_Color in first_material.present else "no",
	)

	view := render.frame_gltf(&submeshes, f32(640) / f32(480))

	fb, fb_err := framebuffer.init(640, 480)
	if fb_err != .None {
		bench_fail("gltf framebuffer build failed")
	}

	defer framebuffer.destroy(&fb)
	renderer: tiled.Renderer
	if !bench_renderer_init(&renderer, 4) {
		bench_fail("gltf render failed")
	}

	defer tiled.renderer_destroy(&renderer)
	if !tiled.shadow_map_draws(&renderer.state, shadows.light_view_projection(), tiled.submesh_casters(&submeshes)) {
		bench_fail("gltf render failed")
	}

	white_tex, tex_err := texture.init_white()
	if tex_err != .None {
		bench_fail("gltf texture build failed")
	}

	white := white_tex
	defer texture.destroy(&white)

	render_all := proc(
		fb: ^framebuffer.Framebuffer,
		submeshes: ^[dynamic]gltf.Submesh,
		white: ^texture.Texture,
		cam: cameras.Camera,
		renderer: ^tiled.Renderer,
	) -> bool {
		for i in 0 ..< len(submeshes^) {
			sub := &submeshes^[i]
			textures := tiled.Pbr_Scene_Textures{}
			if .Base_Color in sub.material.present {
				textures.slots[.Base_Color] = &sub.material.textures[.Base_Color]
			} else {
				textures.slots[.Base_Color] = white
			}
			if !tiled.draw_mesh(
				fb,
				{&sub.mesh, textures, {}, nil},
				cam,
				&renderer.state,
				{.Diffuse, true, i == 0, 0, 0, nil},
				true,
			) {
				return false
			}
		}
		return true
	}
	for _ in 0 ..< 2 {
		if !render_all(&fb, &submeshes, &white, view, &renderer) {
			bench_fail("gltf render failed")
		}
	}

	start := time.now()
	if !render_all(&fb, &submeshes, &white, view, &renderer) {
		bench_fail("gltf render failed")
	}
	fmt.printf(
		"gltf render: %.3f ms/frame, checksum=%016x\n",
		time.duration_milliseconds(time.since(start)),
		framebuffer.checksum(fb.color),
	)
}

run_pbr_profile :: proc(args: []string) {
	width := parse_extent(args, 0, 640)
	height := parse_extent(args, 1, 480)
	repetitions := max(parse_extent(args, 2, 11), 3)
	key := "all" if len(args) <= 3 else args[3]
	workers := parse_extent(args, 4, 0, 0)
	wait_for_profiler := len(args) > 5
	if wait_for_profiler && args[5] != "wait" {
		bench_usage_error(fmt.tprintf("unknown argument '%s': expected wait", args[5]))
	}
	variant_known := key == "all"
	for id in anchor.Variant_Id {
		variant_known ||= anchor.VARIANTS[id].key == key
	}
	if !variant_known {
		bench_usage_error(
			fmt.tprintf(
				"unknown variant '%s': expected all, direct, mr, normal, diffuse-ibl, " +
				"specular-ibl, full, diffuse, diffuse-srgb, clearcoat, sheen or punctual",
				key,
			),
		)
	}

	mesh := load_sphere()

	defer meshes.destroy(&mesh)
	loaded, load_err := materials.load("assets/materials/pbr_demo.rmat")
	if load_err != .None {
		fmt.eprintln("could not load bundled PBR demo material")
		os.exit(1)
	}

	defer materials.destroy(&loaded)
	if .Base_Color not_in loaded.present {
		fmt.eprintln("pbr-profile requires a base-color texture")
		os.exit(1)
	}

	encoded_base, encoded_err := anchor.encoded_base(&loaded)
	if encoded_err != .None {
		fmt.eprintln("could not re-encode base texture")
		os.exit(1)
	}

	defer texture.destroy(&encoded_base)
	_, no_shadow := os.lookup_env_alloc("RASTER_NO_SHADOW", context.temp_allocator)
	shadows_enabled := !no_shadow
	dump_directory := os.get_env_alloc("RASTER_PBR_DUMP_DIR", context.temp_allocator)
	dump_frames := len(dump_directory) != 0
	if dump_frames {
		if err := os.make_directory_all(dump_directory); err != nil {
			fmt.eprintf("pbr-profile: could not create dump directory '{}'\n", dump_directory)
		}
	}

	camera := anchor.CAMERA

	fb, fb_err := framebuffer.init_ex(width, height, env_set("RASTER_HDR"))
	if fb_err != .None {
		fmt.eprintln("could not allocate framebuffer")
		os.exit(1)
	}

	defer framebuffer.destroy(&fb)
	execution := "serial" if workers == 0 else fmt.tprintf("tiled/%d workers", workers)
	fmt.printf(
		"pbr-profile: %d triangles at %dx%d, 2 warmups + %d measured, %s; variants isolate optional PBR maps and include diffuse controls\n",
		len(mesh.indices) / 3,
		width,
		height,
		repetitions,
		execution,
	)

	renderer: tiled.Renderer
	renderer_active := false
	if workers > 0 {
		if !bench_renderer_init(&renderer, workers) {
			fmt.eprintln("could not start tile renderer")
			os.exit(1)
		}

		renderer_active = true
	}
	defer if renderer_active {
		tiled.renderer_destroy(&renderer)
	}
	if renderer_active {
		// Warm the shared pool once up front so early variants don't
		// absorb thread ramp-up.
		for id in anchor.Variant_Id {
			variant := anchor.VARIANTS[id]
			if key != "all" && variant.key != key {
				continue
			}

			textures, material := anchor.variant_scene(&loaded, &encoded_base, id)
			material.clearcoat_roughness = 0.1
			material.sheen_roughness_factor = 0.5
			task := Render_Task {
				fb              = &fb,
				mesh            = &mesh,
				textures        = &textures,
				material        = material,
				camera          = camera,
				renderer        = &renderer,
				shadows_enabled = shadows_enabled,
				workers         = workers,
				shading         = variant.shading,
			}
			for _ in 0 ..< 5 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR tiled warmup render failed")
					os.exit(1)
				}
			}
			break
		}
	}

	shadow := shadows.init()
	defer shadows.destroy(&shadow)

	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	for id in anchor.Variant_Id {
		variant := anchor.VARIANTS[id]
		if key != "all" && variant.key != key {
			continue
		}

		textures, material := anchor.variant_scene(&loaded, &encoded_base, id)
		material.clearcoat_roughness = 0.1
		material.sheen_roughness_factor = 0.5
		task := Render_Task {
			fb              = &fb,
			mesh            = &mesh,
			textures        = &textures,
			material        = material,
			camera          = camera,
			shadow          = &shadow,
			prepared        = &prepared,
			renderer        = &renderer,
			shadows_enabled = shadows_enabled,
			workers         = workers,
			shading         = variant.shading,
		}
		if wait_for_profiler {
			for _ in 0 ..< 2 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR profiler warmup render failed")
					os.exit(1)
				}
			}

			fmt.eprintf(
				"pbr-profile ready: variant=%s (attach perf to this process, then send newline)\n",
				key,
			)
			pause: [1]u8
			_, _ = os.read(os.stdin, pause[:])
		} else {
			for _ in 0 ..< 2 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR warmup render failed")
					os.exit(1)
				}
			}
		}

		times := make([]f64, repetitions, context.temp_allocator)
		median_ms, sampled := sample_ms(Render_Task, 0, times, &task, render_task_once)
		if !sampled {
			fmt.eprintln("PBR stage render failed")
			os.exit(1)
		}
		framebuffer.tonemap(&fb)
		checksum := framebuffer.checksum(fb.color)
		fmt.printf(
			"pbr-profile %s: median %.3f ms/frame, checksum=%016x\n",
			variant.name,
			median_ms,
			checksum,
		)
		if dump_frames {
			path, join_err := filepath.join(
				{dump_directory, fmt.tprintf("pbr-%s-%dx%d.tga", variant.slug, width, height)},
				context.temp_allocator,
			)
			if join_err != nil {
				fmt.eprintf("pbr-profile: failed to join dump path\n")
				continue
			}

			frame := images.Image {
				width  = width,
				height = height,
				pixels = fb.color,
			}
			if err := images.write_tga(path, frame); err != .None {
				fmt.eprintf("pbr-profile: failed to dump '{}'\n", path)
			} else {
				fmt.eprintf("pbr-profile: dumped '{}'\n", path)
			}
		}
	}
}
