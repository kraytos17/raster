package window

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
import "src:executor"
import "src:framebuffer"
import "src:gltf"
import "src:lod"
import "src:logs"
import materials "src:material"
import meshes "src:mesh"
import "src:render"
import "src:shade"
import tx "src:texture"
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

// Rows of a finished picture that one thread copies at a time.
@(private = "file")
COPY_ROWS :: 32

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
	load_options := options
	load_options.gltf_path = path
	unused: cameras.Camera
	if !scene.load(load_options, &model.assets, nil, &unused) {
		err = model.assets.error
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
	return vmath.normalize(vmath.Vec3{0, 3, 4})
}

// The light a panorama gives, or one without strength if nothing stands out in it:
// all its light then comes from the surroundings.
@(private)
sun_of_sky :: proc(sky: ^Sky) -> environments.Sun {
	return sky.sun if sky.has_sun else {toward = vmath.normalize(vmath.Vec3{0, 3, 4})}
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

@(private)
Shot_Kind :: enum {
	Moving, // may be drawn with simpler meshes and shading, at a lower size
	Resting,
	Sample, // one of the images averaged into a resting view
}

// All that drawing one frame reads. What it points to stays as it is until the frame is
// done, see `still`.
@(private)
Shot :: struct {
	kind:          Shot_Kind,
	model:         ^Model,
	settings:      Settings,
	camera:        cameras.Camera,
	width, height: int,
	scale:         f32, // the size chosen by hand, 0 = none
	picture:       ^tx.Texture, // nil = none
	surface:       ^materials.Loaded, // nil = the model's own
	sky:           ^environments.Ibl, // a panorama's light, nil = none
	vantage:       f32,
	anim_time:     f32,
	anim_index:    int,
	sample:        int, // which one, for .Sample
	supersample:   bool,
	antialias:     bool,
	simpler:       bool, // with simpler meshes and shading
	reuse:         bool, // may take pixels from the last frame, if that was drawn so too
	changed:       bool, // more than the camera did since the last shot
	fresh:         bool, // the first of a model
	turning:       bool, // by the turntable
	epoch:         int, // of the view a sample belongs to
	names:         [3]string, // model, material and panorama, for the log
}

// A shot of the window as it is now, at full size and quality.
@(private)
shot_of :: proc(d: ^State, kind: Shot_Kind) -> Shot {
	return {
		kind = kind,
		model = d.model,
		settings = d.settings,
		camera = view_camera(d),
		width = d.fb.width,
		height = d.fb.height,
		scale = d.scaler.fixed,
		picture = &d.picture if d.has_picture else nil,
		surface = d.surface,
		sky = &d.sky.environment if d.has_sky else nil,
		vantage = d.vantage,
		anim_time = d.anim_time,
		anim_index = d.anim_index,
		antialias = d.settings.antialias,
		epoch = d.epoch,
		names = {model_name(d.models[d.index]), d.surface_path, d.sky_path},
	}
}

@(private)
is_shaded :: proc(view: View_Mode) -> bool {
	return view == .Final || view == .Clay
}

// Draws the model and its scenery into `target`, which is display ready only for
// the debug views; the shaded views leave it in HDR for present_view.
@(private = "file")
draw_scene :: proc(
	canvas: ^Canvas,
	drawn: ^Drawn,
	target: ^framebuffer.Framebuffer,
	camera: cameras.Camera,
) -> scene.Failure {
	start := time.tick_now()
	shot := &drawn.shot
	model := shot.model
	settings := &shot.settings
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
	if shot.scale != 0 {
		contrast /= shot.scale
	}

	environment: ^environments.Ibl
	if model.assets.has_environment {
		outdoors := settings.backdrop == .Sky
		environment = &model.assets.sky if outdoors else &model.assets.environment
	}
	if shot.sky != nil {
		environment = shot.sky
	}

	scenery: backdrop.Scenery
	if debug == .None {
		shade := backdrop.STUDIO_SHADE
		if light, found := tiled.authored_sun(model.lights[:]);
		   found && shot.sky != nil && settings.environment {
			radiance := light.color * light.intensity
			shade = backdrop.sun_shade(radiance, sun(model), environment)
		}
		scenery = {
			style       = settings.backdrop,
			environment = environment,
			ground      = &model.ground if settings.floor else nil,
			sun_toward  = sun(model),
			shade       = shade,
			vantage     = shot.vantage,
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
			renderer = canvas.tiles,
			environment = environment if settings.environment else nil,
			openness = &model.assets.openness,
			soft_shadows = settings.soft_shadows,
			variant_index = model.assets.variant_index,
			anim_time = shot.anim_time,
			anim_index = shot.anim_index,
			keep_backdrop = true,
			scenery = &scenery if debug == .None else nil,
			clay = settings.view == .Clay,
			base_override = shot.picture,
			material = shot.surface,
			repeats = model.repeats,
			ao_radius = 0.06 * model.ground.radius if settings.occlusion else 0,
			debug_view = debug,
			lods = model.lods,
			lod_pixels = MOVING_LOD_PIXELS if shot.simpler && debug == .None else 0,
			coarse_contrast = contrast if shot.simpler else 0,
			reuse_contrast = REUSE_CONTRAST if shot.reuse else 0,
		},
		camera,
		&timings,
	)

	drawn.stages[.Backdrop] = f32(timings.backdrop_ms)
	drawn.stages[.Shadows] = f32(timings.anim_ms + timings.shadow_ms)
	drawn.stages[.Surfaces] = f32(timings.draw_ms)
	drawn.stages[.Glass] = f32(timings.transmissive_ms)
	drawn.anim_count = anim_count
	if !ok {
		// Everything needed to see the same frame again.
		logs.error(
			.Render,
			"%s could not be drawn at %dx%d: camera at %.4f %.4f %.4f, yaw %.4f, pitch %.4f, near %.4f, far %.4f, view %v, moving %v, animation %d at %.3f s, variant %d, material %q, panorama %q",
			shot.names[0],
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
			shot.simpler,
			shot.anim_index,
			shot.anim_time,
			model.assets.variant_index,
			shot.names[1],
			shot.names[2],
		)
		return {what = "render failed"}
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

// Renders the shot of `drawn` into the canvas and returns the display ready pixels in
// `frame.color`.
@(private = "file")
render_frame :: proc(
	canvas: ^Canvas,
	drawn: ^Drawn,
) -> (
	frame: framebuffer.Framebuffer,
	failure: scene.Failure,
) {
	shot := &drawn.shot
	settings := &shot.settings
	frame = framebuffer.view(canvas.fb, shot.width, shot.height)
	// The offsets smooth the edges.
	camera := shot.camera
	if shot.kind == .Sample && settings.supersample {
		camera.jitter = framebuffer.sample_offset(shot.sample)
	}

	target := &frame
	if shot.supersample {
		fit_err := framebuffer.fit_samples(canvas.samples, shot.width, shot.height)
		if fit_err != .None {
			return frame, {"supersampling failed", fit_err}
		}
		target = canvas.samples
	}

	failure = draw_scene(canvas, drawn, target, camera)
	if failure.what != "" {
		return frame, failure
	}

	floor: Maybe(f32)
	if settings.floor && is_shaded(settings.view) {
		floor = shot.model.ground.height
	}

	relief := &drawn.relief
	relief_read(
		relief,
		canvas.tiles,
		target.depth,
		target.width,
		target.height,
		shot.width,
		camera,
		floor,
	)

	start := time.tick_now()
	tiles, samples := canvas.tiles, canvas.samples
	if is_shaded(settings.view) {
		bloom := settings.bloom
		failure = scene.present(tiles, &frame, samples, shot.supersample, shot.antialias, bloom)
	} else if shot.antialias {
		// Already display pixels: only the edges need smoothing.
		pixels, ok := tiled.antialias(&frame, tiles)
		if !ok {
			return frame, {what = "anti-aliasing failed: out of memory"}
		}
		frame.color = pixels
	}

	drawn.stages[.Finish] = f32(time.duration_milliseconds(time.tick_since(start)))
	return frame, failure
}

// Draws the shot of `drawn` and fills in the rest of it.
@(private)
draw_shot :: proc(canvas: ^Canvas, drawn: ^Drawn) {
	start := time.tick_now()
	shot := &drawn.shot
	drawn.failure, drawn.stages = {}, {}
	if shot.changed {
		tiled.forget_history(canvas.tiles)
	}

	remembered := tiled.has_history(canvas.tiles, shot.width, shot.height)
	average := canvas.average
	if shot.kind == .Sample {
		if err := framebuffer.accumulator_fit(average, shot.width, shot.height); err != .None {
			drawn.failure = {"refining failed", err}
			return
		}
		if shot.sample == 0 {
			average.count = 0
		}
	}

	frame: framebuffer.Framebuffer
	frame, drawn.failure = render_frame(canvas, drawn)
	if drawn.failure.what != "" {
		return
	}
	if shot.kind == .Sample {
		tiled.accumulate(average, frame.color, canvas.tiles)
	}
	if resize(&drawn.pixels, len(frame.color)) != nil {
		drawn.failure = {
			what = "no memory for the finished picture",
		}
		return
	}

	Rows :: struct {
		to, from: []u32,
		width:    int,
	}

	rows := Rows{drawn.pixels[:], frame.color, shot.width * COPY_ROWS}
	bands := (shot.height + COPY_ROWS - 1) / COPY_ROWS
	executor.execute(Rows, &canvas.tiles.state.executor, bands, &rows, proc(r: ^Rows, band: int) {
		copy(
			r.to[band * r.width:],
			r.from[band * r.width:][:min(r.width, len(r.from) - band * r.width)],
		)
	})

	drawn.first = !remembered && tiled.has_history(canvas.tiles, shot.width, shot.height)
	drawn.ms = f32(time.duration_milliseconds(time.tick_since(start)))
}

// Saves the current view at full size, supersampled, without the overlay.
@(private)
screenshot :: proc(d: ^State) {
	still(d)
	drawn := &d.painter.spare
	drawn.shot = shot_of(d, .Resting)
	drawn.shot.supersample =
		is_shaded(d.settings.view) &&
		d.fb.width * d.fb.height <= framebuffer.SUPERSAMPLE_MAX_PIXELS

	frame, failure := render_frame(&d.painter.canvas, drawn)
	if failure.what != "" {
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
