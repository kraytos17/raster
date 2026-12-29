package content

// What the window shows: the lists of models, panoramas and materials, and a loaded
// model with its lights and floor. Safe on any thread: no SDL, no renderer.

import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "src:app/scene"
import "src:asset"
import "src:backdrop"
import "src:catalogue"
import environments "src:environment"
import "src:gltf"
import "src:lod"
import "src:logs"
import meshes "src:mesh"
import "src:shade"
import "src:shadow"
import "src:tiled"
import "src:vmath"

@(private = "file")
MODEL_DIR :: "assets/models"

@(private = "file")
PANORAMA_DIR :: "assets/panoramas"

@(private = "file")
MATERIAL_DIR :: "assets/materials"

// Degrees the sun moves at a time.
SUN_STEP :: 5

// How close to the horizon and the zenith the sun can be brought, in degrees.
@(private = "file")
SUN_LOWEST :: 2

@(private = "file")
SUN_HIGHEST :: 88

// What each view draws in place of the shaded picture.
Model :: struct {
	assets:    scene.Assets,
	lights:    [dynamic]gltf.Light, // the model's, or with the sun turned
	ground:    backdrop.Ground,
	triangles: int,
	draws:     int,
	clips:     int, // animation clips
	sun_turn:  int, // how far the sun was moved by hand, in degrees
	sun_lift:  int,
	lods:      []lod.Chain, // simplified meshes, by submesh
	repeats:   []f32, // texture coordinates across the model, by submesh
	sky_sun:   Maybe(environments.Sun), // a panorama's, in place of its own
}

// The entries of `dir` whose names end in `suffix`, as paths, in no particular order.
// In the temporary allocator; none, with a warning, if it cannot be listed.
@(private = "file")
list_files :: proc(dir, suffix: string) -> [dynamic]string {
	paths := make([dynamic]string, context.temp_allocator)
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		logs.warn(.Load, "cannot list %q: %v", dir, err)
		return paths
	}
	for info in infos {
		if strings.has_suffix(info.name, suffix) {
			append(&paths, strings.concatenate({dir, "/", info.name}, context.temp_allocator))
		}
	}
	return paths
}

// Every panorama in the panorama directory, in the order of their list. In the temporary
// allocator.
list_panoramas :: proc(list: ^catalogue.Panoramas) -> []string {
	paths := list_files(PANORAMA_DIR, ".hdr")
	slice.sort_by_with_data(paths[:], proc(a, b: string, data: rawptr) -> bool {
			listing := (^catalogue.Panoramas)(data)
			_, first := catalogue.find_panorama(listing, model_name(a))
			_, second := catalogue.find_panorama(listing, model_name(b))
			return first < second if first != second else a < b
		}, list)
	return paths[:]
}

// The file after `current`: the first one after none, and none after the last.
next_path :: proc(paths: []string, current: string) -> (path: string, found: bool) {
	at, listed := slice.linear_search(paths, current)
	next := at + 1 if listed else 0
	if next >= len(paths) {
		return "", false
	}
	return paths[next], true
}

// Every binary glTF in the model directory and every folder there that holds a
// text glTF of its own name, in the order of the catalogue, and the test shape last.
// Loose text glTF files there are test fixtures.
list_models :: proc(models: ^[dynamic]string, list: ^catalogue.Catalogue) {
	infos, err := os.read_all_directory_by_path(MODEL_DIR, context.temp_allocator)
	if err != nil {
		logs.warn(.Load, "cannot list %q: %v", MODEL_DIR, err)
		return
	}
	for info in infos {
		if strings.has_suffix(info.name, ".glb") {
			append(models, strings.concatenate({MODEL_DIR, "/", info.name}))
		} else if info.type == .Directory {
			path := strings.concatenate({MODEL_DIR, "/", info.name, "/", info.name, ".gltf"})
			if os.exists(path) {
				append(models, path)
			} else {
				delete(path)
			}
		}
	}

	slice.sort_by_with_data(models[:], proc(a, b: string, data: rawptr) -> bool {
			listing := (^catalogue.Catalogue)(data)
			first, second := model_name(a), model_name(b)
			ranks := [2]int{catalogue.rank(listing, first), catalogue.rank(listing, second)}
			return ranks[0] < ranks[1] if ranks[0] != ranks[1] else first < second
		}, list)

	append(models, strings.clone(scene.TEST_SHAPE))
	logs.debug(.Load, "%d models", len(models))
}

model_name :: proc(path: string) -> string {
	if path == scene.TEST_SHAPE {
		return "Test sphere"
	}

	name := path
	if slash := strings.last_index_byte(name, '/'); slash >= 0 {
		name = name[slash + 1:]
	}
	if dot := strings.last_index_byte(name, '.'); dot > 0 {
		name = name[:dot]
	}
	return name
}

model_destroy :: proc(model: ^Model) {
	scene.destroy(&model.assets)
	delete(model.lights)
	backdrop.ground_destroy(&model.ground)
	for &chain in model.lods {
		lod.destroy(&chain)
	}

	delete(model.lods)
	delete(model.repeats)
	model^ = {}
}

// Loads `path` into an empty `model`, without its shadow map: see update_shadows.
// Safe on any thread. A failed load leaves the model empty.
model_load :: proc(
	model: ^Model,
	path, variant: string,
	hard_shadows: bool,
) -> (
	ok: bool,
	err: asset.Error,
) {
	load_err := scene.load(path, variant, !hard_shadows, &model.assets, nil)
	if load_err != nil {
		switch e in load_err {
		case asset.Error:
			err = e
		case scene.Variant_Error:
			err = .UnsupportedGltf
		case scene.Shadow_Error:
			err = .UnsupportedGltf
		}
		model_destroy(model)
		return false, err
	}
	for &sub in model.assets.submeshes {
		// The floor goes under the pose that is drawn first.
		gltf.apply_animation(&sub, 0, 0)
		model.triangles += len(sub.mesh.indices) / 3
		for part in sub.parts {
			model.clips = max(model.clips, len(part.rig.anims))
		}
	}

	model.draws = len(model.assets.submeshes)
	model.repeats = make([]f32, model.draws)
	model.ground = backdrop.ground_init(model.assets.submeshes[:])
	for sub, i in model.assets.submeshes {
		model.repeats[i] = repeats_across(sub.mesh, 2 * model.ground.radius)
	}

	// Poses would move a mesh away from what its levels were made for.
	still: meshes.Mesh
	list := make([]^meshes.Mesh, model.draws)
	defer delete(list)
	for &sub, i in model.assets.submeshes {
		list[i] = &sub.mesh if len(sub.parts) == 0 else &still
	}

	model.lods = lod.build(list, lod.cache_directory(context.temp_allocator))
	append(&model.lights, ..model.assets.lights[:])
	return true, .None
}

// How far texture coordinates get over `width`, on average, or 1 without any.
@(private = "file")
repeats_across :: proc(mesh: meshes.Mesh, width: f32) -> f32 {
	if len(mesh.uvs) != len(mesh.positions) {
		return 1
	}

	surface, covered: f64
	for i := 0; i + 2 < len(mesh.indices); i += 3 {
		a, b, c := mesh.indices[i], mesh.indices[i + 1], mesh.indices[i + 2]
		origin, corner := mesh.positions[a], mesh.uvs[a]
		across := vmath.cross(mesh.positions[b] - origin, mesh.positions[c] - origin)
		surface += f64(vmath.length(across))
		u, v := mesh.uvs[b] - corner, mesh.uvs[c] - corner
		covered += f64(abs(u.x * v.y - u.y * v.x))
	}
	if covered <= 0 || surface <= 0 || width <= 0 {
		return 1
	}
	return f32(math.sqrt(surface / covered)) / width
}

// Gives still meshes the tangents that the relief of a material needs.
add_tangents :: proc(model: ^Model) {
	for &sub in model.assets.submeshes {
		mesh := &sub.mesh
		count := len(mesh.positions)
		if len(sub.parts) == 0 &&
		   len(mesh.tangents) != count &&
		   len(mesh.uvs) == count &&
		   len(mesh.normals) == count {
			mesh.tangents.allocator = mesh.positions.allocator
			meshes.compute_tangent_frames(mesh)
		}
	}
}

// Every bundled material but the one for the tests, in name order. In the temporary
// allocator.
list_materials :: proc() -> []string {
	paths := list_files(MATERIAL_DIR, ".rmat")
	if demo, found := slice.linear_search(paths[:], MATERIAL_DIR + "/pbr_demo.rmat"); found {
		unordered_remove(&paths, demo)
	}
	slice.sort(paths[:])
	return paths[:]
}

// Unit vector toward the sun.
sun :: proc(model: ^Model) -> vmath.Vec3 {
	if light, found := tiled.authored_sun(model.lights[:]); found {
		return vmath.normalize(-light.direction)
	}
	return vmath.normalize(shadow.DEFAULT_SUN_TOWARD)
}

// The light a panorama gives, or one without strength if nothing stands out in it:
// all its light then comes from the surroundings.
sun_of_sky :: proc(sky: ^Sky) -> environments.Sun {
	return sky.sun if sky.has_sun else {toward = vmath.normalize(shadow.DEFAULT_SUN_TOWARD)}
}

// Moves the sun by degrees about the vertical and up. False, with the sun where it
// was, if that would take it past the horizon or the zenith.
move_sun :: proc(model: ^Model, turn, lift: int) -> bool {
	light, found := tiled.authored_sun(model.assets.lights[:])
	if !found {
		light = {
			direction = {0, -3, -4},
			color     = shade.SCENE_SUN_SCALE,
			intensity = 1,
		}
	}

	sky_sun, has_sky_sun := model.sky_sun.?
	if has_sky_sun {
		light = {
			direction = -sky_sun.toward,
			color     = sky_sun.radiance,
			intensity = 1,
			size      = sky_sun.size,
			reflected = sky_sun.reflected,
		}
	}

	light.kind = .Directional
	total_turn, total_lift := (model.sun_turn + turn) %% 360, model.sun_lift + lift
	toward := vmath.normalize(-light.direction)
	if total_lift != 0 {
		height := math.to_degrees(math.asin(clamp(toward.y, -1, 1))) + f32(total_lift)
		if lift != 0 && (height < SUN_LOWEST || height > SUN_HIGHEST) {
			return false
		}

		around := math.atan2(toward.x, toward.z)
		s, c := math.sincos(around)
		up, out := math.sincos(math.to_radians(height))
		toward = {out * s, up, out * c}
	}

	model.sun_turn, model.sun_lift = total_turn, total_lift
	clear(&model.lights)
	if total_turn == 0 && total_lift == 0 && !has_sky_sun {
		append(&model.lights, ..model.assets.lights[:])
		return true
	}

	s, c := math.sincos(math.to_radians(f32(total_turn)))
	light.direction = -vmath.Vec3 {
		toward.x * c + toward.z * s,
		toward.y,
		toward.z * c - toward.x * s,
	}

	append(&model.lights, light)
	for other in model.assets.lights {
		if other.kind != .Directional {
			append(&model.lights, other)
		}
	}
	return true
}
