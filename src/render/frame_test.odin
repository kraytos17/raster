package render

import "core:slice"
import "core:testing"
import "src:asset"
import "src:camera"
import envmap "src:environment"
import "src:framebuffer"
import "src:gltf"
import materials "src:material"
import meshes "src:mesh"
import "src:openness"
import "src:pbr"
import "src:texture"
import "src:tiled"
import "src:vmath"

@(private = "file")
WIDTH :: 64
@(private = "file")
HEIGHT :: 48
@(private = "file")
CENTER :: HEIGHT / 2 * WIDTH + WIDTH / 2
@(private = "file")
CAMERA :: camera.Camera {
	position = {0, 0, 3},
}

// One white triangle submesh and what gltf_frame needs to draw it.
@(private = "file")
Scene :: struct {
	submeshes: [dynamic]gltf.Submesh,
	white:     texture.Texture,
	renderer:  tiled.Renderer,
}

@(private = "file")
triangle_submesh :: proc() -> gltf.Submesh {
	sub := gltf.Submesh {
		mesh = make_test_triangle({0, 0, 1}, false),
	}
	sub.material.factors = pbr.material_default()
	return sub
}

@(private = "file")
scene_init :: proc(t: ^testing.T, scene: ^Scene) {
	scene.white = make_solid_texture(t, 0xFFFFFFFF)
	testing.expect(t, tiled.renderer_init(&scene.renderer, 2), "renderer")
	append(&scene.submeshes, triangle_submesh())
}

// Materials here only borrow textures, so only the meshes are freed.
@(private = "file")
scene_destroy :: proc(scene: ^Scene) {
	for &sub in scene.submeshes {
		meshes.destroy(&sub.mesh)
	}
	delete(scene.submeshes)
	texture.destroy(&scene.white)
	tiled.renderer_destroy(&scene.renderer)
}

@(private = "file")
base_frame :: proc(scene: ^Scene) -> Frame {
	return {
		submeshes = &scene.submeshes,
		white = &scene.white,
		renderer = &scene.renderer,
		variant_index = -1,
	}
}

@(private = "file")
draw_frame :: proc(
	t: ^testing.T,
	frame: Frame,
	cam := CAMERA,
	loc := #caller_location,
) -> framebuffer.Framebuffer {
	fb, err := framebuffer.init_ex(WIDTH, HEIGHT, true)
	testing.expect_value(t, err, framebuffer.Error.None, loc = loc)
	_, ok := gltf_frame(&fb, frame, cam)
	testing.expect(t, ok, "frame renders", loc = loc)
	return fb
}

@(private = "file")
hdr_at :: proc(fb: framebuffer.Framebuffer, pixel := CENTER) -> vmath.Vec3 {
	return vmath.Vec3(fb.hdr[pixel])
}

// A triangle with one image in every texture slot the loader reads.
@(private = "file")
ALL_SLOTS ::
	`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],` +
	`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},` +
	`"material":0}]}],"accessors":[` +
	`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` +
	`"min":[-1,-1,0],"max":[1,1,0]},` +
	`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
	`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"}],"bufferViews":[` +
	`{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":36},` +
	`{"buffer":0,"byteOffset":72,"byteLength":24}],"buffers":[{"byteLength":96,"uri":` +
	`"data:application/octet-stream;base64,` +
	`AACAvwAAgL8AAAAAAACAPwAAgL8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIA/AAAAAAAAAAAAAIA/` +
	`AAAAAAAAAAAAAIA/AAAAAAAAAAAAAIA/AAAAAAAAAD8AAIA/"}],` +
	`"images":[{"uri":"data:image/png;base64,` +
	`iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNgYGBgAAAABQABeqhXUAAAAABJ` +
	`RU5ErkJggg=="}],"textures":[{"source":0}],"materials":[{` +
	`"pbrMetallicRoughness":{"baseColorTexture":{"index":0},` +
	`"metallicRoughnessTexture":{"index":0}},"normalTexture":{"index":0},` +
	`"occlusionTexture":{"index":0},"emissiveTexture":{"index":0},"extensions":{` +
	`"KHR_materials_clearcoat":{"clearcoatFactor":1,"clearcoatTexture":{"index":0},` +
	`"clearcoatRoughnessTexture":{"index":0}},` +
	`"KHR_materials_specular":{"specularTexture":{"index":0},` +
	`"specularColorTexture":{"index":0}},` +
	`"KHR_materials_retroreflection":{"retroreflectionFactor":1,` +
	`"retroreflectionTexture":{"index":0}},` +
	`"KHR_materials_sheen":{"sheenColorFactor":[1,1,1],"sheenColorTexture":{"index":0},` +
	`"sheenRoughnessTexture":{"index":0}},` +
	`"KHR_materials_anisotropy":{"anisotropyStrength":1,"anisotropyTexture":{"index":0}},` +
	`"KHR_materials_iridescence":{"iridescenceFactor":1,"iridescenceTexture":{"index":0},` +
	`"iridescenceThicknessTexture":{"index":0}},` +
	`"KHR_materials_transmission":{"transmissionFactor":1,` +
	`"transmissionTexture":{"index":0}},` +
	`"KHR_materials_volume":{"thicknessFactor":1,"thicknessTexture":{"index":0}}}}]}`

// The renderer refuses a texture read in another colour space than it expects, so
// whatever the loader makes has to be drawn here.
@(test)
test_every_loaded_texture_slot_can_be_drawn :: proc(t: ^testing.T) {
	text := string(ALL_SLOTS)
	submeshes, err := gltf.parse(transmute([]byte)text, "")
	if !testing.expect_value(t, err, asset.Error.None) {
		return
	}

	scene: Scene
	scene.submeshes = submeshes
	scene.white = make_solid_texture(t, 0xFFFFFFFF)
	testing.expect(t, tiled.renderer_init(&scene.renderer, 2), "renderer")
	defer {
		gltf.destroy(&scene.submeshes)
		texture.destroy(&scene.white)
		tiled.renderer_destroy(&scene.renderer)
	}

	fb := draw_frame(t, base_frame(&scene))
	framebuffer.destroy(&fb)
}

@(test)
test_keep_backdrop_preserves_uncovered_pixels :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	for keep in ([]bool{false, true}) {
		fb, err := framebuffer.init(WIDTH, HEIGHT)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		slice.fill(fb.color, 0xFF00FF00)
		frame := base_frame(&scene)
		frame.keep_backdrop = keep
		_, ok := gltf_frame(&fb, frame, CAMERA)
		testing.expect(t, ok, "frame renders")
		testing.expect_value(t, fb.color[0], u32(keep ? 0xFF00FF00 : tiled.SCENE_CLEAR_COLOR))
		testing.expect(t, fb.depth[CENTER] != 0, "triangle drawn either way")
		testing.expect(t, fb.color[CENTER] != 0xFF00FF00, "triangle not drawn over backdrop")
	}
}

// Clay and the base override replace the picture, except that a cut-out keeps
// its own.
@(test)
test_clay_and_base_override_replace_base_colour :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	red_texture := make_solid_texture(t, 0xFFFF0000)
	defer texture.destroy(&red_texture)
	green_texture := make_solid_texture(t, 0xFF00FF00)
	defer texture.destroy(&green_texture)
	material := &scene.submeshes[0].material
	material.textures[.Base_Color] = red_texture
	material.present += {.Base_Color}

	shown :: proc(t: ^testing.T, frame: Frame) -> vmath.Vec3 {
		fb := draw_frame(t, frame)
		defer framebuffer.destroy(&fb)
		return hdr_at(fb)
	}
	frame := base_frame(&scene)
	own := shown(t, frame)
	testing.expectf(t, own.x > 2 * own.y, "own base: %v", own)

	frame.base_override = &green_texture
	overridden := shown(t, frame)
	testing.expectf(t, overridden.y > 2 * overridden.x, "override: %v", overridden)

	material.factors.alpha_mode = .Mask
	cutout := shown(t, frame)
	testing.expectf(t, cutout.x > 2 * cutout.y, "cut-out lost its picture: %v", cutout)

	frame.base_override = nil
	frame.clay = true
	clay := shown(t, frame)
	testing.expectf(t, abs(clay.x - clay.y) < 0.1 * clay.x, "clay is grey: %v", clay)
}

@(test)
test_variant_index_selects_the_material_or_hides_the_submesh :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	sub := &scene.submeshes[0]
	variant := sub.material
	variant.factors.unlit = true
	variant.factors.base_color = {1, 0, 0}
	append(
		&sub.variants,
		gltf.Variant{material = variant, present = true},
		gltf.Variant{material = variant, present = false},
	)
	defer delete(sub.variants)

	frame := base_frame(&scene)
	frame.variant_index = 0
	chosen := draw_frame(t, frame)
	defer framebuffer.destroy(&chosen)
	testing.expect_value(t, hdr_at(chosen), vmath.Vec3{1, 0, 0})

	for index in ([]int{1, 2}) {
		frame.variant_index = index
		hidden := draw_frame(t, frame)
		defer framebuffer.destroy(&hidden)
		testing.expectf(t, hidden.depth[CENTER] == 0, "variant %d is drawn", index)
	}
}

@(test)
test_environment_lights_metal :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	factors := &scene.submeshes[0].material.factors
	factors.metallic = 1
	factors.perceptual_roughness = 0.5
	environment, err := envmap.load(ENVIRONMENT_PATH)
	testing.expect_value(t, err, asset.Error.None)
	defer envmap.destroy_ibl(&environment)

	frame := base_frame(&scene)
	without := draw_frame(t, frame)
	defer framebuffer.destroy(&without)
	frame.environment = &environment
	with := draw_frame(t, frame)
	defer framebuffer.destroy(&with)
	before, after := hdr_at(without), hdr_at(with)
	testing.expectf(
		t,
		after.x + after.y + after.z > before.x + before.y + before.z,
		"environment adds no light: %v vs %v",
		after,
		before,
	)
	testing.expect(t, slice.equal(without.depth, with.depth), "lighting moved depth")
}

// A mirror in a closed box shows none of the bright light outside.
@(test)
test_a_box_hides_the_environment_from_a_mirror :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	factors := &scene.submeshes[0].material.factors
	factors.metallic = 1
	factors.perceptual_roughness = 0

	white, black := make_solid_texture(t, 0xFFFFFFFF), make_solid_texture(t, 0xFF000000)
	defer texture.destroy(&white)
	defer texture.destroy(&black)
	environment: envmap.Ibl
	errs: [2]texture.Error
	environment.specular, errs[0] = envmap.init(&white)
	environment.irradiance, errs[1] = envmap.init(&black)
	testing.expect_value(t, errs, [2]texture.Error{})
	defer envmap.destroy_ibl(&environment)

	box: meshes.Mesh
	defer meshes.destroy(&box)
	for corner in 0 ..< 8 {
		append(
			&box.positions,
			vmath.Vec3 {
				4 if corner & 1 != 0 else -4,
				4 if corner & 2 != 0 else -4,
				4 if corner & 4 != 0 else -4,
			},
		)
	}
	for side in ([6][4]u32{{0, 1, 3, 2}, {4, 5, 7, 6}, {0, 1, 5, 4}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 3, 7, 5}}) {
		append(&box.indices, side[0], side[1], side[2], side[0], side[2], side[3])
	}
	volume := openness.build({&box})
	defer openness.destroy(&volume)

	frame := base_frame(&scene)
	dark := draw_frame(t, frame)
	defer framebuffer.destroy(&dark)
	frame.environment = &environment
	open := draw_frame(t, frame)
	defer framebuffer.destroy(&open)
	frame.openness = &volume
	boxed := draw_frame(t, frame)
	defer framebuffer.destroy(&boxed)
	sunlit := hdr_at(dark).x
	testing.expectf(t, hdr_at(open).x > 0.8, "in the open: %v", hdr_at(open))
	testing.expectf(t, hdr_at(boxed).x < sunlit + 0.05, "in a box: %v", hdr_at(boxed))
}

// Directions either side of x = 0 or y = 0 behind the map (z < 0) encode to
// opposite halves of one border edge. Their light must still agree.
@(test)
test_environment_is_continuous_across_the_map_border :: proc(t: ^testing.T) {
	environment, err := envmap.load(ENVIRONMENT_PATH)
	testing.expect_value(t, err, asset.Error.None)
	defer envmap.destroy_ibl(&environment)

	step :: 1e-5
	for i in 0 ..= 40 {
		across := f32(i) / 20 - 1
		pairs := [2][2]vmath.Vec3 {
			{{-step, across, -0.5}, {step, across, -0.5}},
			{{across, -step, -0.5}, {across, step, -0.5}},
		}
		for pair in pairs {
			a, b := vmath.octahedral_encode(pair[0]), vmath.octahedral_encode(pair[1])
			for light in ([]^envmap.Map{&environment.irradiance, &environment.specular}) {
				for level in 0 ..< len(light.levels) {
					near := envmap.sample(light, a.x, a.y, f32(level))
					far := envmap.sample(light, b.x, b.y, f32(level))
					difference := near - far
					testing.expectf(
						t,
						max(abs(difference.x), abs(difference.y), abs(difference.z)) < 0.002,
						"%v vs %v, level %d of %d: %v vs %v",
						pair[0],
						pair[1],
						level,
						len(light.levels),
						near,
						far,
					)
				}
			}
		}
	}
}

// Behind a transmissive surface, then a blended one in front of it, the blend
// composites over the result.
@(test)
test_blended_surface_composites_over_a_transmissive_one :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	scene.submeshes[0].material.factors.transmission = 1
	alone := draw_frame(t, base_frame(&scene))
	defer framebuffer.destroy(&alone)

	glass := triangle_submesh()
	glass.material.factors.alpha_mode = .Blend
	glass.material.factors.alpha = 0.5
	glass.material.factors.unlit = true
	glass.material.factors.base_color = {1, 0, 0}
	for &position in glass.mesh.positions {
		position.z += 0.1
	}
	append(&scene.submeshes, glass)
	both := draw_frame(t, base_frame(&scene))
	defer framebuffer.destroy(&both)

	want := vmath.Vec3{0.5, 0, 0} + hdr_at(alone) * 0.5
	difference := hdr_at(both) - want
	testing.expectf(
		t,
		max(abs(difference.x), abs(difference.y), abs(difference.z)) < 1e-3,
		"blended over transmissive: %v, want %v",
		hdr_at(both),
		want,
	)
}

// Occlusion darkens opaque creases; a blended surface in front of them is drawn
// afterwards and keeps its full light.
@(test)
test_ambient_occlusion_does_not_darken_blended_surfaces :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	// A floor running from the wall toward the eye.
	floor := triangle_submesh()
	clear(&floor.mesh.positions)
	clear(&floor.mesh.indices)
	clear(&floor.mesh.normals)
	clear(&floor.mesh.uvs)
	append(
		&floor.mesh.positions,
		vmath.Vec3{-2, -0.3, 1.5},
		vmath.Vec3{2, -0.3, 1.5},
		vmath.Vec3{0, -0.3, -0.5},
	)
	append(&floor.mesh.normals, vmath.Vec3{0, 1, 0}, vmath.Vec3{0, 1, 0}, vmath.Vec3{0, 1, 0})
	append(&floor.mesh.uvs, vmath.Vec2{}, vmath.Vec2{}, vmath.Vec2{})
	append(&floor.mesh.indices, 0, 1, 2)
	append(&scene.submeshes, floor)

	frame := base_frame(&scene)
	plain := draw_frame(t, frame)
	defer framebuffer.destroy(&plain)
	frame.ao_radius = 0.5
	occluded := draw_frame(t, frame)
	defer framebuffer.destroy(&occluded)
	testing.expect(t, !slice.equal(plain.hdr, occluded.hdr), "no crease to darken")

	glass := triangle_submesh()
	glass.material.factors.alpha_mode = .Blend
	glass.material.factors.unlit = true
	glass.material.factors.base_color = {1, 0, 0}
	for &position in glass.mesh.positions {
		position = position * 4 + {0, 0, 1.6}
	}
	append(&scene.submeshes, glass)
	covered := draw_frame(t, frame)
	defer framebuffer.destroy(&covered)
	for pixel in 0 ..< WIDTH * HEIGHT {
		color := hdr_at(covered, pixel)
		if color != {1, 0, 0} {
			testing.expectf(t, false, "pixel %d: %v", pixel, color)
			break
		}
	}
}

@(test)
test_submesh_textures_bind_to_their_own_slots :: proc(t: ^testing.T) {
	white: texture.Texture
	material: materials.Loaded
	textures: tiled.Pbr_Scene_Textures
	bind_submesh_textures(&material, &textures, &white, nil)
	testing.expect(t, textures.slots[.Base_Color] == &white, "white stands in for a missing base map")
	testing.expect(t, textures.slots[.Normal] == nil && textures.environment == nil, "unbound maps")

	material.present += {.Base_Color}
	material.present += {.Metallic_Roughness}
	material.present += {.Normal}
	material.present += {.Emissive}
	material.present += {.Occlusion}
	material.present += {.Clearcoat}
	material.present += {.Clearcoat_Roughness}
	material.present += {.Specular}
	material.present += {.Specular_Color}
	material.present += {.Sheen_Color}
	material.present += {.Sheen_Roughness}
	material.present += {.Anisotropy}
	material.present += {.Iridescence}
	material.present += {.Iridescence_Thickness}
	material.present += {.Transmission}
	material.present += {.Thickness}
	material.has_environment = true
	textures = {}
	bind_submesh_textures(&material, &textures, &white, nil)
	bound := [?][2]rawptr {
		{textures.slots[.Base_Color], &material.textures[.Base_Color]},
		{textures.slots[.Metallic_Roughness], &material.textures[.Metallic_Roughness]},
		{textures.slots[.Normal], &material.textures[.Normal]},
		{textures.slots[.Emissive], &material.textures[.Emissive]},
		{textures.slots[.Occlusion], &material.textures[.Occlusion]},
		{textures.slots[.Clearcoat], &material.textures[.Clearcoat]},
		{textures.slots[.Clearcoat_Roughness], &material.textures[.Clearcoat_Roughness]},
		{textures.slots[.Specular], &material.textures[.Specular]},
		{textures.slots[.Specular_Color], &material.textures[.Specular_Color]},
		{textures.slots[.Sheen_Color], &material.textures[.Sheen_Color]},
		{textures.slots[.Sheen_Roughness], &material.textures[.Sheen_Roughness]},
		{textures.slots[.Anisotropy], &material.textures[.Anisotropy]},
		{textures.slots[.Iridescence], &material.textures[.Iridescence]},
		{textures.slots[.Iridescence_Thickness], &material.textures[.Iridescence_Thickness]},
		{textures.slots[.Thickness], &material.textures[.Thickness]},
		// The material's map scales its transmission factor; the copy of the
		// frame is bound by gltf_frame.
		{textures.slots[.Transmission], &material.textures[.Transmission]},
		{textures.environment, &material.environment},
	}
	for pair, i in bound {
		testing.expectf(t, pair[0] == pair[1], "slot %d", i)
	}
	testing.expect(t, textures.background == nil, "frame copy bound without a frame")
}

@(test)
test_debug_view_shows_blended_surfaces_as_solid :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	factors := &scene.submeshes[0].material.factors
	factors.alpha_mode = .Blend
	factors.alpha = 0
	factors.base_color = {1, 0, 0}

	fb, err := framebuffer.init(WIDTH, HEIGHT)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	frame := base_frame(&scene)
	frame.debug_view = .Albedo
	_, ok := gltf_frame(&fb, frame, CAMERA)
	testing.expect(t, ok, "debug frame renders")
	testing.expect_value(t, fb.color[CENTER], u32(0xFFFF0000))
}

// An animated rig reports its clips and gets a fresh shadow map each frame; a
// static scene keeps the one rendered at load.
@(test)
test_animated_scenes_refresh_the_shadow_map :: proc(t: ^testing.T) {
	scene: Scene
	scene_init(t, &scene)
	defer scene_destroy(&scene)
	clips: [3]gltf.Animation
	shared := gltf.Rig_Shared {
		anims = clips[:],
	}
	rig := gltf.Skin_Rig {
		shared = &shared,
	}
	sub := &scene.submeshes[0]
	append(&sub.parts, gltf.Anim_Part{rig = &rig})
	defer delete(sub.parts)

	fb, err := framebuffer.init(WIDTH, HEIGHT)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	for animated in ([]bool{false, true}) {
		shared.has_anim = animated
		slice.zero(scene.renderer.state.shadow_map.depth)
		count, ok := gltf_frame(&fb, base_frame(&scene), CAMERA)
		testing.expect(t, ok, "frame renders")
		testing.expect_value(t, count, 3)
		rendered := slice.any_of_proc(
			scene.renderer.state.shadow_map.depth,
			proc(depth: f32) -> bool { return depth != 0 },
		)
		testing.expect_value(t, rendered, animated)
	}
}

// The viewer's two-step OBJ path draws what one tiled draw does, and its soft
// variant also shadows the receiver.
@(test)
test_obj_frame_uses_the_prepared_shadow_map :: proc(t: ^testing.T) {
	mesh := make_test_shadow_scene()
	defer meshes.destroy(&mesh)
	// A small occluder, so that the shadow's edge crosses the receiver.
	for &position in mesh.positions[3:] {
		position = vmath.Vec3{0, 3, 4} + (position - {0, 3, 4}) * 0.15
	}
	white := make_solid_texture(t, 0xFFFFFFFF)
	defer texture.destroy(&white)
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)
	inline_shadows := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &white} }, {}, face_camera(), true, .Diffuse)
	defer framebuffer.destroy(&inline_shadows)
	lit := render_pbr(t, &mesh, { slots = #partial {.Base_Color = &white} }, {}, face_camera(), false, .Diffuse)
	defer framebuffer.destroy(&lit)

	for soft in ([]bool{true, false}) {
		testing.expect(t, obj_prepare(&renderer, &mesh, soft), "prepare")
		fb, err := framebuffer.init(64, 64)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		testing.expect(t, obj_frame(&fb, &mesh, &white, &renderer, face_camera()), "frame")
		if soft {
			changed := 0
			for color, i in fb.color {
				changed += int(fb.depth[i] > 0 && red(color) < red(lit.color[i]))
			}
			testing.expectf(t, changed > 20, "soft shadow darkens %d pixels", changed)
			testing.expect(t, !same_color(fb, inline_shadows), "soft shadows look hard")
		} else {
			testing.expect(t, same_color(fb, inline_shadows), "hard shadows differ")
		}
	}
}
