package window

import "src:shadow"
// What the window shows: the model list, the loaded model with its lights and
// floor, and how one frame of it is drawn.

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "src:app/cli"
import "src:app/scene"
import "src:asset"
import "src:backdrop"
import cameras "src:camera"
import "src:catalogue"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:lod"
import "src:logs"
import meshes "src:mesh"
import "src:render"
import "src:shade"
import "src:tiled"
import "src:vmath"

@(private = "file")
MODEL_DIR :: "assets/models"

@(private = "file")
PANORAMA_DIR :: "assets/panoramas"

@(private = "file")
MATERIAL_DIR :: "assets/materials"

@(private = "file")
SCREENSHOT_DIR :: "screenshots"

@(private = "file")
DEBUG_BACKGROUND :: 0xFF0E1014

// How far a simplified mesh may stray on screen while the picture moves.
@(private = "file")
MOVING_LOD_PIXELS :: 0.5

// How much neighbouring pixels of a surface may differ, as a share of their
// brightness, for it to be shaded coarsely while the picture moves. Fine patterns
// on cloth start to smudge at 0.2.
@(private = "file")
MOVING_CONTRAST :: 0.1

// How much a surface may have changed since the last frame, as a share of its
// brightness, for its pixels to be reused while only the camera moves. More dulls fine
// detail.
@(private = "file")
REUSE_CONTRAST :: 0.1

// Degrees the sun moves at a time.
@(private)
SUN_STEP :: 5

// How close to the horizon and the zenith the sun can be brought, in degrees.
@(private = "file")
SUN_LOWEST :: 2

@(private = "file")
SUN_HIGHEST :: 88

@(private)
View_Mode :: enum {
	Final,
	Clay,
	Albedo,
	Normals,
	Roughness_Metal,
	Wireframe,
	Depth,
}

@(private)
VIEW_NAMES := [View_Mode]string {
	.Final           = "final render",
	.Clay            = "clay: lighting only",
	.Albedo          = "albedo",
	.Normals         = "normals",
	.Roughness_Metal = "roughness (green) + metal (blue)",
	.Wireframe       = "wireframe",
	.Depth           = "depth",
}

@(private)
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

// Every panorama in the panorama directory, in the order of their list. In the temporary
// allocator.
@(private)
list_panoramas :: proc(list: ^catalogue.Panoramas) -> []string {
	paths := make([dynamic]string, context.temp_allocator)
	infos, err := os.read_all_directory_by_path(PANORAMA_DIR, context.temp_allocator)
	if err != nil {
		logs.warn(.Load, "cannot list %q: %v", PANORAMA_DIR, err)
		return nil
	}
	for info in infos {
		if strings.has_suffix(info.name, ".hdr") {
			path := strings.concatenate({PANORAMA_DIR, "/", info.name}, context.temp_allocator)
			append(&paths, path)
		}
	}

	context.user_ptr = list
	slice.sort_by(paths[:], proc(a, b: string) -> bool {
		listing := (^catalogue.Panoramas)(context.user_ptr)
		_, first := catalogue.find_panorama(listing, model_name(a))
		_, second := catalogue.find_panorama(listing, model_name(b))
		return first < second if first != second else a < b
	})
	return paths[:]
}

// The file after `current`: the first one after none, and none after the last.
@(private)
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
@(private)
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

	context.user_ptr = list
	slice.sort_by(models[:], proc(a, b: string) -> bool {
		listing := (^catalogue.Catalogue)(context.user_ptr)
		first, second := model_name(a), model_name(b)
		ranks := [2]int{catalogue.rank(listing, first), catalogue.rank(listing, second)}
		return ranks[0] < ranks[1] if ranks[0] != ranks[1] else first < second
	})

	append(models, strings.clone(scene.TEST_SHAPE))
	logs.debug(.Load, "%d models", len(models))
}

@(private)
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

@(private)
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
@(private)
model_load :: proc(
	model: ^Model,
	options: cli.Options,
	path: string,
) -> (
	ok: bool,
	err: asset.Error,
) {
	load_err := scene.load(path, options.variant_arg, !options.hard_shadows, &model.assets, nil)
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
@(private)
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
@(private)
list_materials :: proc() -> []string {
	paths := make([dynamic]string, context.temp_allocator)
	infos, err := os.read_all_directory_by_path(MATERIAL_DIR, context.temp_allocator)
	if err != nil {
		logs.warn(.Load, "cannot list %q: %v", MATERIAL_DIR, err)
		return nil
	}
	for info in infos {
		if strings.has_suffix(info.name, ".rmat") && info.name != "pbr_demo.rmat" {
			path := strings.concatenate({MATERIAL_DIR, "/", info.name}, context.temp_allocator)
			append(&paths, path)
		}
	}

	slice.sort(paths[:])
	return paths[:]
}

// Unit vector toward the sun.
@(private)
sun :: proc(model: ^Model) -> vmath.Vec3 {
	if light, found := tiled.authored_sun(model.lights[:]); found {
		return vmath.normalize(-light.direction)
	}
	return vmath.normalize(shadow.DEFAULT_SUN_TOWARD)
}

// The light a panorama gives, or one without strength if nothing stands out in it:
// all its light then comes from the surroundings.
@(private)
sun_of_sky :: proc(sky: ^Sky) -> environments.Sun {
	return sky.sun if sky.has_sun else {toward = vmath.normalize(shadow.DEFAULT_SUN_TOWARD)}
}

@(private)
update_shadows :: proc(model: ^Model, renderer: ^tiled.Renderer, soft: bool) {
	if !render.gltf_shadows(
		renderer,
		&model.assets.submeshes,
		model.lights[:],
		soft,
		model.assets.variant_index,
	) {
		logs.error(.Shadow, "the shadow map could not be drawn")
	}
}

// Moves the sun by degrees about the vertical and up. False, with the sun where it
// was, if that would take it past the horizon or the zenith.
@(private)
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

// Where the time of a frame goes.
@(private)
Stage :: enum {
	Backdrop,
	Shadows, // and animation
	Surfaces,
	Glass, // and what blends over it
	Finish, // tone mapping, bloom and smooth edges
	Upload,
}

// Each new frame moves the averages of the stages by this much.
@(private = "file")
STAGE_BLEND :: 0.15

@(private)
add_stage :: proc(d: ^State, stage: Stage, ms: f64) {
	d.frame_stages[stage] += f32(ms)
	if !d.supersampled {
		d.stages[stage] += (f32(ms) - d.stages[stage]) * STAGE_BLEND
	}
}

// The time since `start`, which moves on to now.
@(private)
record_stage :: proc(d: ^State, stage: Stage, start: ^time.Tick) {
	now := time.tick_now()
	add_stage(d, stage, time.duration_milliseconds(time.tick_diff(start^, now)))
	start^ = now
}

// Draws the model and its scenery into `target`, which is display ready only for
// the debug views; the shaded views leave it in HDR for present_view.
@(private)
draw_scene :: proc(
	d: ^State,
	target: ^framebuffer.Framebuffer,
	camera: cameras.Camera,
	moving := false,
	reuse := false,
	cache: ^backdrop.Cache = nil,
) -> scene.Failure {
	start := time.tick_now()
	model := d.model
	settings := d.settings
	debug: tiled.Debug_View
	switch settings.view {
	case .Final, .Clay:
	case .Albedo:
		debug = .Albedo
	case .Normals:
		debug = .Normals
	case .Roughness_Metal:
		debug = .Roughness_Metal
	case .Wireframe:
		debug = .Wireframe
	case .Depth:
		debug = .Depth
	}

	// Rougher at a size chosen for speed.
	contrast: f32 = MOVING_CONTRAST
	if fixed, ok := d.scaler.fixed.?; ok {
		contrast /= fixed
	}

	environment: ^environments.Ibl
	if model.assets.has_environment {
		outdoors := settings.backdrop == .Sky
		environment = &model.assets.sky if outdoors else &model.assets.environment
	}
	if d.has_sky {
		environment = &d.sky.environment
	}

	scenery: backdrop.Scenery
	if debug == .None {
		shade := backdrop.STUDIO_SHADE
		if light, found := tiled.authored_sun(model.lights[:]);
		   found && d.has_sky && settings.environment {
			radiance := light.color * light.intensity
			shade = backdrop.sun_shade(radiance, sun(model), environment)
		}
		scenery = {
			style       = settings.backdrop,
			environment = environment,
			ground      = &model.ground if settings.floor else nil,
			sun_toward  = sun(model),
			shade       = shade,
			vantage     = d.vantage,
		}
	} else {
		slice.fill(target.color, DEBUG_BACKGROUND)
		slice.fill(target.depth, 0)
	}

	timings: render.Frame_Timings
	anim_count, ok := render.gltf_frame(
		target,
		{
			submeshes = &model.assets.submeshes,
			white = &model.assets.white,
			lights = model.lights[:],
			renderer = d.tiles,
			environment = environment if settings.environment else nil,
			openness = &model.assets.openness,
			soft_shadows = settings.soft_shadows,
			variant_index = model.assets.variant_index,
			anim_time = d.anim_time,
			anim_index = d.anim_index,
			keep_backdrop = true,
			scenery = &scenery if debug == .None else nil,
			scenery_cache = cache,
			clay = settings.view == .Clay,
			base_override = &d.picture if d.has_picture else nil,
			material = d.surface,
			repeats = model.repeats,
			ao_radius = 0.06 * model.ground.radius if settings.occlusion else 0,
			debug_view = debug,
			lods = model.lods,
			lod_pixels = MOVING_LOD_PIXELS if moving && debug == .None else 0,
			coarse_contrast = contrast if moving else 0,
			reuse_contrast = REUSE_CONTRAST if reuse else 0,
		},
		camera,
		&timings,
	)

	add_stage(d, .Backdrop, timings.backdrop_ms)
	add_stage(d, .Shadows, timings.anim_ms + timings.shadow_ms)
	add_stage(d, .Surfaces, timings.draw_ms)
	add_stage(d, .Glass, timings.transmissive_ms)
	d.anim_count = anim_count
	if !ok {
		// Everything needed to see the same frame again.
		logs.error(
			.Render,
			"%s could not be drawn at %dx%d: camera at %.4f %.4f %.4f, yaw %.4f, pitch %.4f, near %.4f, far %.4f, view %v, moving %v, animation %d at %.3f s, variant %d, material %q, panorama %q",
			model_name(d.models[d.index]),
			target.width,
			target.height,
			camera.position.x,
			camera.position.y,
			camera.position.z,
			camera.yaw,
			camera.pitch,
			camera.near_plane,
			camera.far_plane,
			settings.view,
			moving,
			d.anim_index,
			d.anim_time,
			model.assets.variant_index,
			d.surface_path,
			d.sky_path,
		)
		return {.Render, .None}
	}

	logs.trace(
		.Render,
		"%dx%d drawn in %.2f ms: camera at %.3f %.3f %.3f, yaw %.3f, pitch %.3f",
		target.width,
		target.height,
		time.duration_milliseconds(time.tick_since(start)),
		camera.position.x,
		camera.position.y,
		camera.position.z,
		camera.yaw,
		camera.pitch,
	)
	return {}
}

// Renders `width` x `height` into the window's framebuffer and returns the display
// ready pixels in `frame.color`. `jitter` offsets the picture within its pixels.
@(private)
render_frame :: proc(
	d: ^State,
	width, height: int,
	supersample: bool,
	jitter: [2]f32,
	antialias: bool,
	moving := false, // may be drawn with simpler meshes and shading
	reuse := false, // may take pixels from the last frame, if that was drawn so too
	cache: ^backdrop.Cache = nil, // for the scenery of a view drawn more than once
) -> (
	frame: framebuffer.Framebuffer,
	failure: scene.Failure,
) {
	frame = framebuffer.view(&d.fb, width, height)
	camera := view_camera(d)
	camera.jitter = jitter
	target := &frame
	// Only the first picture of a model and screenshots need it: too large to keep.
	defer if supersample {
		framebuffer.destroy(&d.samples)
		d.samples = {}
	}
	if supersample {
		if fit_err := framebuffer.fit_samples(&d.samples, width, height); fit_err != .None {
			return frame, {.Supersample, fit_err}
		}
		target = &d.samples
	}

	failure = draw_scene(d, target, camera, moving, reuse, cache)
	if failure.step != .None || tiled.interrupted(d.tiles) {
		return frame, failure
	}

	start := time.tick_now()
	if d.settings.view == .Final || d.settings.view == .Clay {
		bloom := d.settings.bloom
		failure = scene.present(d.tiles, &frame, &d.samples, supersample, antialias, bloom)
	} else if antialias {
		// Already display pixels: only the edges need smoothing.
		pixels, ok := tiled.antialias(&frame, d.tiles)
		if !ok {
			return frame, {.Antialias, .None}
		}
		frame.color = pixels
	}

	record_stage(d, .Finish, &start)
	return frame, failure
}

// Saves the current view at full size, supersampled, without the overlay.
@(private)
screenshot :: proc(d: ^State) {
	shaded := d.settings.view == .Final || d.settings.view == .Clay
	supersample := shaded && d.fb.width * d.fb.height <= framebuffer.SUPERSAMPLE_MAX_PIXELS
	frame, failure := render_frame(
		d,
		d.fb.width,
		d.fb.height,
		supersample,
		{},
		d.settings.antialias,
	)
	if failure.step != .None {
		scene.report(failure)
		return
	}

	png, ok := framebuffer.encode_png(&frame, frame.width, frame.height)
	if !ok {
		logs.error(.App, "a screenshot of %dx%d cannot be encoded", frame.width, frame.height)
		toast(d, "screenshot failed: could not encode")
		return
	}

	defer delete(png)
	if err := os.make_directory_all(SCREENSHOT_DIR); err != nil && err != .Exist {
		logs.error(.App, "cannot create %q: %v", SCREENSHOT_DIR, err)
		toast(d, "screenshot failed: cannot create screenshots/")
		return
	}
	path := fmt.tprintf(
		"%s/%s-%d.png",
		SCREENSHOT_DIR,
		model_name(d.models[d.index]),
		time.time_to_unix_nano(time.now()) / 1_000_000,
	)
	if err := os.write_entire_file(path, png[:]); err != nil {
		logs.error(.App, "cannot write %q: %v", path, err)
		toast(d, "screenshot failed: cannot write")
		return
	}

	logs.info(.App, "saved %q, %dx%d, %d KB", path, frame.width, frame.height, len(png) / 1024)
	toast(d, "saved %s", path)
}
