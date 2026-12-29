package scene

import "core:os"
import "core:strconv"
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
import "src:texture"
import "src:tiled"

Variant_Error :: enum {
	None,
	Index_Out_Of_Range,
	Unknown_Name,
}

Shadow_Error :: enum {
	None,
	Not_Drawn,
}

// Why a scene could not be loaded: the asset, the variant asked for, or its
// shadow map. Nil means it loaded.
Load_Error :: union #shared_nil {
	asset.Error,
	Variant_Error,
	Shadow_Error,
}

@(private)
resolve_variant :: proc(arg: string, names: []string) -> (index: int, result: Variant_Error) {
	if arg == "" {
		return -1, .None
	}
	if parsed, ok_parse := strconv.parse_int(arg); ok_parse {
		if parsed < 0 || parsed >= len(names) {
			return -1, .Index_Out_Of_Range
		}
		return parsed, .None
	}
	for name, name_index in names {
		if name == arg {
			return name_index, .None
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
	authored:        Maybe(cameras.Camera), // the file's own camera, if it has one
	lights:          [dynamic]gltf.Light,
	variant_names:   [dynamic]string,
	variant_index:   int,
	tex:             texture.Texture,
	white:           texture.Texture,
	environment:     environments.Ibl,
	has_environment: bool,
	sky:             environments.Ibl, // the light of an open sky, with has_environment
	openness:        openness.Volume, // where the model blocks reflections, may be empty
}

// Loads the glTF scene at `path`, or the default OBJ scene when it is empty.
// On failure the message is logged and `assets` holds what destroy frees.
//
// A nil `renderer` leaves the shadow map to the caller, and touches nothing
// shared, so a glTF scene may then be loaded on any thread. The OBJ scene needs
// a renderer.
load :: proc(
	path: string,
	variant: string,
	soft_shadows: bool,
	assets: ^Assets,
	renderer: ^tiled.Renderer,
) -> Load_Error {
	assets.variant_index = -1
	if path != "" {
		load_gltf_scene(path, variant, soft_shadows, assets, renderer) or_return
		environment, environment_err := environments.load(STUDIO_PATH)
		sky: environments.Ibl
		if environment_err == .None {
			sky, environment_err = environments.load(render.ENVIRONMENT_PATH)
		}
		if environment_err != .None {
			environments.destroy_ibl(&environment)
			logs.warn(.Environment, "environment lighting is off: %v", environment_err)
			return nil
		}

		assets.environment, assets.sky, assets.has_environment = environment, sky, true
		return nil
	}

	MESH_PATH :: "assets/models/clipping_sphere.obj"
	TEXTURE_PATH :: "assets/textures/pbr_base.tga"
	mesh, mesh_err := meshes.load_obj(MESH_PATH)
	if mesh_err != .None {
		logs.error(.Load, "could not load %s: %v", MESH_PATH, mesh_err)
		return mesh_err
	}

	assets.mesh = mesh
	image, tga_err := images.load_tga(TEXTURE_PATH)
	if tga_err != .None {
		logs.error(.Load, "could not load %s: %v", TEXTURE_PATH, tga_err)
		return tga_err
	}

	defer delete(image.pixels)
	tex, tex_err := texture.init(image.width, image.height, image.pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		logs.error(.Load, "no texture for the built-in scene: %v", tex_err)
		return texture.asset_error(tex_err)
	}

	assets.tex = tex
	if !render.obj_prepare(renderer, &assets.mesh, soft_shadows) {
		logs.error(.Shadow, "the shadow map could not be drawn")
		return Shadow_Error.Not_Drawn
	}
	return nil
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
	decoded := images.load(data) or_return
	pixels, width, height := decoded.pixels, decoded.width, decoded.height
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
	path: string,
	variant: string,
	soft_shadows: bool,
	loaded: ^Assets,
	renderer: ^tiled.Renderer,
) -> Load_Error {
	submeshes: [dynamic]gltf.Submesh
	load_err: asset.Error
	authored_cam: gltf.Authored_Camera
	if path == TEST_SHAPE {
		submeshes, load_err = test_shape()
	} else {
		submeshes, load_err = gltf.load(
			path,
			authored_camera = &authored_cam,
			lights = &loaded.lights,
			variant_names = &loaded.variant_names,
		)
	}
	if load_err != .None {
		logs.error(.Load, "could not load %s: %v", path, load_err)
		return load_err
	}
	if authored_cam.fov_y > 0 {
		loaded.authored = cameras.from_forward(
			authored_cam.position,
			authored_cam.forward,
			authored_cam.fov_y,
			authored_cam.near,
			authored_cam.far,
		)
	}

	loaded.submeshes = submeshes
	// The file may ask for front faces alone, but from behind nothing would be left.
	if gltf.is_one_sided(submeshes[:]) {
		gltf.show_both_sides(submeshes[:])
		logs.debug(.Load, "all of the model faces one way, back faces are drawn too")
	}
	if variant != "" {
		resolved_index, resolve_result := resolve_variant(variant, loaded.variant_names[:])
		switch resolve_result {
		case .Index_Out_Of_Range:
			logs.error(
				.Load,
				"variant %s is out of range: the model has %d",
				variant,
				len(loaded.variant_names),
			)
			return Variant_Error.Index_Out_Of_Range
		case .Unknown_Name:
			logs.error(
				.Load,
				"unknown variant %q, the model has %v",
				variant,
				loaded.variant_names[:],
			)
			return Variant_Error.Unknown_Name
		case .None:
			loaded.variant_index = resolved_index
		}
	}

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if white_err != .None {
		logs.error(.Load, "no texture for untextured surfaces: %v", white_err)
		return asset.Error.AllocationFailed
	}

	loaded.white = white
	if renderer != nil &&
	   !render.gltf_shadows(
			   renderer,
			   &loaded.submeshes,
			   loaded.lights[:],
			   soft_shadows,
			   loaded.variant_index,
		   ) {
		logs.error(.Shadow, "the shadow map could not be drawn")
		return Shadow_Error.Not_Drawn
	}

	loaded.openness = openness.build(gltf.solid_meshes(loaded.submeshes[:]))
	return nil
}
