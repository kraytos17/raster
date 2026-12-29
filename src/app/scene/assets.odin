package scene

import "core:os"
import "core:strconv"
import "src:app/cli"
import "src:asset"
import cameras "src:camera"
import environments "src:environment"
import "src:gltf"
import "src:images"
import "src:logs"
import meshes "src:mesh"
import "src:openness"
import "src:pbr"
import "src:render"
import "src:targa"
import "src:texture"
import "src:tiled"

Variant_Resolve :: enum {
	Ok,
	Index_Out_Of_Range,
	Unknown_Name,
}

@(private)
resolve_variant :: proc(arg: string, names: []string) -> (index: int, result: Variant_Resolve) {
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

// Softboxes in a dark room, which light a glTF scene unless something else is asked
// for.
@(private = "file")
STUDIO_PATH :: "assets/textures/studio.ibl"

// Everything the app loads before drawing, for either scene kind.
Assets :: struct {
	mesh:            meshes.Mesh,
	submeshes:       [dynamic]gltf.Submesh,
	authored_cam:    gltf.Authored_Camera,
	lights:          [dynamic]gltf.Light,
	variant_names:   [dynamic]string,
	variant_index:   int,
	tex:             texture.Texture,
	white:           texture.Texture,
	environment:     environments.Ibl,
	has_environment: bool,
	sky:             environments.Ibl, // the light of an open sky, with has_environment
	openness:        openness.Volume, // where the model blocks reflections, may be empty
	error:           asset.Error, // why a glTF scene failed to load
}

// Loads the glTF scene of `options`, or the default OBJ scene. On failure the
// message is logged and `loaded` holds what app_assets_destroy frees.
//
// A nil `renderer` leaves the shadow map to the caller, and touches nothing
// shared, so a glTF scene may then be loaded on any thread. The OBJ scene needs
// a renderer.
load :: proc(
	options: cli.Options,
	loaded: ^Assets,
	renderer: ^tiled.Renderer,
	camera: ^cameras.Camera,
) -> bool {
	loaded.variant_index = -1
	if options.gltf_path != "" {
		load_gltf_scene(options, loaded, renderer, camera) or_return
		environment, environment_err := environments.load(STUDIO_PATH)
		sky: environments.Ibl
		if environment_err == .None {
			sky, environment_err = environments.load(render.ENVIRONMENT_PATH)
		}
		if environment_err != .None {
			environments.destroy_ibl(&environment)
			logs.warn(.Environment, "environment lighting is off: %v", environment_err)
			return true
		}

		loaded.environment, loaded.sky, loaded.has_environment = environment, sky, true
		return true
	}

	MESH_PATH :: "assets/models/clipping_sphere.obj"
	TEXTURE_PATH :: "assets/textures/pbr_base.tga"
	mesh, mesh_err := meshes.load_obj(MESH_PATH)
	if mesh_err != .None {
		logs.error(.Load, "could not load %s: %v", MESH_PATH, mesh_err)
		return false
	}

	loaded.mesh = mesh
	image, tga_err := targa.load(TEXTURE_PATH)
	if tga_err != .None {
		logs.error(.Load, "could not load %s: %v", TEXTURE_PATH, tga_err)
		return false
	}

	defer delete(image.pixels)
	tex, tex_err := texture.init(image.width, image.height, image.pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		logs.error(.Load, "no texture for the built-in scene: %v", tex_err)
		return false
	}

	loaded.tex = tex
	if !render.obj_prepare(renderer, &loaded.mesh, !options.hard_shadows) {
		logs.error(.Shadow, "the shadow map could not be drawn")
		return false
	}
	return true
}


destroy :: proc(loaded: ^Assets) {
	gltf.destroy(&loaded.submeshes)
	meshes.destroy(&loaded.mesh)
	texture.destroy(&loaded.tex)
	texture.destroy(&loaded.white)
	environments.destroy_ibl(&loaded.environment)
	environments.destroy_ibl(&loaded.sky)
	openness.destroy(&loaded.openness)
	for name in loaded.variant_names {
		delete(name)
	}

	delete(loaded.variant_names)
	delete(loaded.lights)
}

// A path that stands for a built-in sphere with a checker, to try pictures on.
TEST_SHAPE :: "builtin:sphere"

@(private = "file")
test_shape :: proc() -> (submeshes: [dynamic]gltf.Submesh, err: asset.Error) {
	data, read_err := os.read_entire_file("assets/textures/checker.png", context.allocator)
	if read_err != nil {
		return nil, asset.fail(
			.Load,
			.FileNotFound,
			"cannot read assets/textures/checker.png: %v",
			read_err,
		)
	}

	defer delete(data)
	pixels, width, height := images.decode(data) or_return
	defer delete(pixels)
	mesh := meshes.load_obj("assets/models/clipping_sphere.obj") or_return
	// The file runs its texture coordinates from the bottom and leftward as seen
	// from outside; pictures read from the top and rightward.
	for &uv in mesh.uvs {
		uv = {1 - uv.x, 1 - uv.y}
	}

	meshes.compute_tangent_frames(&mesh)
	checker, texture_err := texture.init(width, height, pixels, .Tiled_4x4, .Srgb)
	if texture_err != .None {
		meshes.destroy(&mesh)
		return nil, asset.fail(
			.Load,
			.AllocationFailed,
			"no texture for the checker of %dx%d: %v",
			width,
			height,
			texture_err,
		)
	}

	checker.mag_filter, checker.min_filter = .Linear, .Linear_Mipmap_Linear
	append(
		&submeshes,
		gltf.Submesh {
			mesh = mesh,
			material = {
				factors = pbr.material_default(),
				textures = #partial{.Base_Color = checker},
				present = {.Base_Color},
			},
		},
	)
	return submeshes, .None
}

@(private)
load_gltf_scene :: proc(
	options: cli.Options,
	loaded: ^Assets,
	renderer: ^tiled.Renderer,
	camera: ^cameras.Camera,
) -> bool {
	submeshes: [dynamic]gltf.Submesh
	load_err: asset.Error
	if options.gltf_path == TEST_SHAPE {
		submeshes, load_err = test_shape()
	} else {
		submeshes, load_err = gltf.load(
			options.gltf_path,
			authored_camera = &loaded.authored_cam,
			lights = &loaded.lights,
			variant_names = &loaded.variant_names,
		)
	}
	if load_err != .None {
		loaded.error = load_err
		logs.error(.Load, "could not load %s: %v", options.gltf_path, load_err)
		return false
	}

	loaded.submeshes = submeshes
	// The file may ask for front faces alone, but from behind nothing would be left.
	if gltf.is_one_sided(submeshes[:]) {
		gltf.show_both_sides(submeshes[:])
		logs.debug(.Load, "all of the model faces one way, back faces are drawn too")
	}
	if options.variant_arg != "" {
		resolved_index, resolve_result := resolve_variant(
			options.variant_arg,
			loaded.variant_names[:],
		)
		switch resolve_result {
		case .Index_Out_Of_Range:
			loaded.error = .UnsupportedGltf
			logs.error(
				.Load,
				"variant %s is out of range: the model has %d",
				options.variant_arg,
				len(loaded.variant_names),
			)
			return false
		case .Unknown_Name:
			loaded.error = .UnsupportedGltf
			logs.error(
				.Load,
				"unknown variant %q, the model has %v",
				options.variant_arg,
				loaded.variant_names[:],
			)
			return false
		case .Ok:
			loaded.variant_index = resolved_index
		}
	}

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if white_err != .None {
		loaded.error = .AllocationFailed
		logs.error(.Load, "no texture for untextured surfaces: %v", white_err)
		return false
	}

	loaded.white = white
	soft := !options.hard_shadows
	if renderer != nil &&
	   !render.gltf_shadows(
			   renderer,
			   &loaded.submeshes,
			   loaded.lights[:],
			   soft,
			   loaded.variant_index,
		   ) {
		logs.error(.Shadow, "the shadow map could not be drawn")
		return false
	}
	if loaded.authored_cam.fov_y > 0 {
		camera^ = cameras.from_forward(
			loaded.authored_cam.position,
			loaded.authored_cam.forward,
			loaded.authored_cam.fov_y,
			loaded.authored_cam.near,
			loaded.authored_cam.far,
		)
	} else {
		camera^ = render.frame_gltf(&loaded.submeshes, f32(options.width) / f32(options.height))
	}

	loaded.openness = openness.build(gltf.solid_meshes(loaded.submeshes[:]))
	return true
}
