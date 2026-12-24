package bench

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:time"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"

matches_variant :: proc(key: string, variant: Variant) -> bool {
	switch key {
	case "all":
		return true
	case "direct":
		return variant.name == "direct only"
	case "mr":
		return variant.name == "metallic-roughness only"
	case "normal":
		return variant.name == "normal map only"
	case "diffuse-ibl":
		return variant.name == "diffuse IBL only"
	case "specular-ibl":
		return variant.name == "specular IBL only"
	case "full":
		return variant.name == "full material"
	case "diffuse":
		return variant.name == "diffuse baseline"
	case "diffuse-srgb":
		return variant.name == "diffuse with sRGB base"
	case "clearcoat", "sheen", "punctual":
		return variant.slug == key
	}
	return false
}

// Positive decimal digits, else fallback; zero falls back like the C++
// parse_extent.
variant_textures :: proc(
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^texture.Texture2D,
	variant: Variant,
) -> (
	textures: tiled.Pbr_Scene_Textures,
	material: pbr.Material,
) {
	base := &loaded.base_color_texture
	if variant.base_encoded {
		base = encoded_base
	}

	textures = tiled.Pbr_Scene_Textures {
		base = base,
	}
	if variant.use_mr {
		textures.metallic_roughness = &loaded.metallic_roughness_texture
	}
	if variant.use_normal {
		textures.normal_map = &loaded.normal_map_texture
	}
	if variant.use_env {
		textures.environment = &loaded.environment
	}

	material = loaded.factors
	material.env_specular_scale = variant.env_specular_scale
	material.clearcoat = variant.clearcoat
	material.clearcoat_roughness = 0.1
	material.sheen_color_factor = variant.sheen
	material.sheen_roughness_factor = 0.5
	textures.lights = variant.lights
	return textures, material
}

run_gltf :: proc(args: []string) {
	if len(args) < 3 {
		bench_fail("gltf path required")
	}

	path := args[2]
	submeshes, load_err := gltf.load(path)
	if load_err != .None {
		bench_fail(fmt.tprintf("gltf load failed: %v", load_err))
	}

	defer gltf.destroy_submeshes(&submeshes)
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
		"yes" if first_material.has_base_color_texture else "no",
	)

	mins := submeshes[0].mesh.positions[0]
	maxs := mins
	for i in 0 ..< len(submeshes) {
		for position in submeshes[i].mesh.positions {
			mins.x = min(mins.x, position.x)
			mins.y = min(mins.y, position.y)
			mins.z = min(mins.z, position.z)
			maxs.x = max(maxs.x, position.x)
			maxs.y = max(maxs.y, position.y)
			maxs.z = max(maxs.z, position.z)
		}
	}

	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(tiled.SCENE_FOV_Y / 2))
	tan_half_x := tan_half_y * (f32(640) / f32(480))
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
	camera := camera.FREE_LOOK_CAMERA {
		position = {center.x, center.y, center.z + dist},
	}

	fb, fb_err := memory.framebuffer_init(640, 480)
	if fb_err != .None {
		bench_fail("gltf framebuffer build failed")
	}

	defer memory.framebuffer_destroy(&fb)
	renderer: tiled.Tile_Renderer
	if !tiled.tile_renderer_init(&renderer, 4) {
		bench_fail("gltf render failed")
	}

	defer tiled.tile_renderer_destroy(&renderer)
	renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
	renderer.state.use_deferred_shading = bench_deferred_enabled()
	if !tiled.shadow_map_tiled_multi(
		&renderer.state,
		tiled.scene_light_view_projection(),
		&submeshes,
	) {
		bench_fail("gltf render failed")
	}

	white_tex, tex_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		bench_fail("gltf texture build failed")
	}

	white := white_tex
	defer texture.destroy(&white)

	render_all := proc(
		fb: ^memory.Framebuffer,
		submeshes: ^[dynamic]gltf.Submesh,
		white: ^texture.Texture2D,
		cam: camera.FREE_LOOK_CAMERA,
		renderer: ^tiled.Tile_Renderer,
	) -> bool {
		for i in 0 ..< len(submeshes^) {
			sub := &submeshes^[i]
			textures := tiled.Pbr_Scene_Textures{}
			if sub.material.has_base_color_texture {
				textures.base = &sub.material.base_color_texture
			} else {
				textures.base = white
			}
			if !tiled.scene_tiled(
				fb,
				&sub.mesh,
				&textures,
				{},
				cam,
				&renderer.state,
				true,
				.Diffuse,
				nil,
				nil,
				{},
				i == 0,
				true,
			) {
				return false
			}
		}
		return true
	}
	for _ in 0 ..< 2 {
		if !render_all(&fb, &submeshes, &white, camera, &renderer) {
			bench_fail("gltf render failed")
		}
	}

	start := time.now()
	if !render_all(&fb, &submeshes, &white, camera, &renderer) {
		bench_fail("gltf render failed")
	}
	fmt.printf(
		"gltf render: %.3f ms/frame, checksum=%016x\n",
		time.duration_milliseconds(time.since(start)),
		checksum_framebuffer(fb.color),
	)
}

run_pbr_profile :: proc(args: []string) {
	width := parse_extent(args, 2, 640)
	height := parse_extent(args, 3, 480)
	repetitions := max(parse_extent(args, 4, 11), 3)
	key := "all" if len(args) <= 5 else args[5]
	workers := 0 if len(args) <= 6 else parse_extent(args, 6, 0)
	wait_for_profiler := len(args) > 7 && args[7] == "wait"
	valid_key := false
	for candidate in VARIANT_KEYS {
		if key == candidate {
			valid_key = true
			break
		}
	}
	if !valid_key {
		fmt.eprintf(
			"pbr-profile variant must be all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse, diffuse-srgb, clearcoat, sheen, or punctual\n",
		)
		os.exit(1)
	}

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		fmt.eprintln("could not load bundled clipping sphere OBJ")
		os.exit(1)
	}

	defer assets.mesh_destroy(&mesh)
	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	if load_err != .None {
		fmt.eprintln("could not load bundled PBR demo material")
		os.exit(1)
	}

	defer assets.loaded_pbr_material_destroy(&loaded)
	if !loaded.has_base_color_texture {
		fmt.eprintln("pbr-profile requires a base-color texture")
		os.exit(1)
	}

	// Encoded base: mip-0 texels of the sRGB base rearranged to row-major,
	// re-encoded as byte-domain (mirrors the bench's encoded_base image).
	base_level := loaded.base_color_texture.levels[0]
	pixels := make([]u32, base_level.width * base_level.height, context.temp_allocator)
	for row in 0 ..< base_level.height {
		for col in 0 ..< base_level.width {
			pixels[row * base_level.width + col] =
				base_level.texels[texture.layout_index(.Tiled_4x4, base_level.width, base_level.height, row, col)]
		}
	}

	encoded_base, encoded_err := texture.init(
		base_level.width,
		base_level.height,
		pixels,
		.Tiled_4x4,
		.Encoded_Bytes,
	)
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

	camera := camera.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}

	fb, fb_err := memory.framebuffer_init_ex(width, height, bench_hdr_enabled())
	if fb_err != .None {
		fmt.eprintln("could not allocate framebuffer")
		os.exit(1)
	}

	defer memory.framebuffer_destroy(&fb)
	execution := "serial" if workers == 0 else fmt.tprintf("tiled/%d workers", workers)
	fmt.printf(
		"pbr-profile: %d triangles at %dx%d, 2 warmups + %d measured, %s; variants isolate optional PBR maps and include diffuse controls\n",
		len(mesh.indices) / 3,
		width,
		height,
		repetitions,
		execution,
	)

	renderer: tiled.Tile_Renderer
	renderer_active := false
	if workers > 0 {
		if !tiled.tile_renderer_init(&renderer, workers) {
			fmt.eprintln("could not start tile renderer")
			os.exit(1)
		}

		renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
		renderer.state.use_deferred_shading = bench_deferred_enabled()
		renderer_active = true
	}
	defer if renderer_active {
		tiled.tile_renderer_destroy(&renderer)
	}
	if renderer_active {
		// Warm the shared pool once up front so early variants don't
		// absorb thread ramp-up.
		for variant in VARIANTS {
			if !matches_variant(key, variant) {
				continue
			}

			textures, material := variant_textures(&loaded, &encoded_base, variant)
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

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	for variant in VARIANTS {
		if !matches_variant(key, variant) {
			continue
		}

		textures, material := variant_textures(&loaded, &encoded_base, variant)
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
		for i in 0 ..< repetitions {
			start := time.now()
			if !render_task_once(&task) {
				fmt.eprintln("PBR stage render failed")
				os.exit(1)
			}
			times[i] = time.duration_milliseconds(time.since(start))
		}

		slice.sort(times)
		memory.present_tonemap(&fb)
		checksum := checksum_framebuffer(fb.color)
		fmt.printf(
			"pbr-profile %s: median %.3f ms/frame, checksum=%016x\n",
			variant.name,
			times[len(times) / 2],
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

			frame := assets.Tga_Image {
				width  = width,
				height = height,
				pixels = fb.color,
			}
			if err := assets.write_tga(path, frame); err != .None {
				fmt.eprintf("pbr-profile: failed to dump '{}'\n", path)
			} else {
				fmt.eprintf("pbr-profile: dumped '{}'\n", path)
			}
		}
	}
}
