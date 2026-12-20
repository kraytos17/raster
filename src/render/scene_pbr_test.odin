package render

import "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:vmath"

// Serial halves of the PBR scene tests in tests/test_scene.cpp. Tiled
// halves are deferred to M6 with the TileExecutor port.

// Double-wound triangle facing `normal`, all UVs centered (filtering
// irrelevant), default tangent frames.
@(private = "file")
make_test_triangle :: proc(normal: vmath.Vec3, allocator := context.allocator) -> assets.Mesh {
	mesh := assets.Mesh{}
	append(&mesh.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&mesh.normals, normal, normal, normal)
	append(&mesh.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&mesh.indices, 0, 1, 2, 0, 2, 1)
	return mesh
}

// Shadow fixture from test_scene.cpp: face-on receiver plus an occluder
// square perpendicular to the sun, behind the main camera.
@(private = "file")
make_test_shadow_scene :: proc(allocator := context.allocator) -> assets.Mesh {
	sun := vmath.Vec3{0, 0.6, 0.8}
	center := vmath.Vec3{0, 3, 4}
	side := vmath.normalize(vmath.cross(sun, vmath.Vec3{0, 1, 0}))
	up := vmath.normalize(vmath.cross(sun, side))
	half := f32(3)
	corners := [4]vmath.Vec3 {
		{
			center.x - half * side.x - half * up.x,
			center.y - half * side.y - half * up.y,
			center.z - half * side.z - half * up.z,
		},
		{
			center.x + half * side.x - half * up.x,
			center.y + half * side.y - half * up.y,
			center.z + half * side.z - half * up.z,
		},
		{
			center.x + half * side.x + half * up.x,
			center.y + half * side.y + half * up.y,
			center.z + half * side.z + half * up.z,
		},
		{
			center.x - half * side.x + half * up.x,
			center.y - half * side.y + half * up.y,
			center.z - half * side.z + half * up.z,
		},
	}
	facing := vmath.Vec3{0, 0.6, 0.8}
	mesh := assets.Mesh{}
	append(
		&mesh.positions,
		{-1, -1, 0},
		{1, -1, 0},
		{0, 1, 0},
		corners[0],
		corners[1],
		corners[2],
		corners[3],
	)
	append(&mesh.normals, facing, facing, facing, facing, facing, facing, facing)
	append(
		&mesh.uvs,
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
	)
	append(&mesh.indices, 0, 1, 2, 0, 2, 1, 3, 4, 5, 3, 5, 6, 3, 5, 4, 3, 6, 5)
	return mesh
}

@(private = "file")
PBR_ANCHOR_CAMERA :: FREE_LOOK_CAMERA {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

@(private = "file")
make_pbr_test_texture :: proc(
	t: ^testing.T,
	pixel: u32,
	space: memory.Texture_Color_Space,
) -> memory.Texture2D {
	tex, err := memory.texture_init(1, 1, []u32{pixel}, .Tiled_4x4, space)
	testing.expect_value(t, err, memory.Texture_Error.None)
	return tex
}

// Renders one frame through render_scene_pbr; caller destroys the framebuffer.
@(private = "file")
render_pbr_anchor :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	width, height: int,
	camera: FREE_LOOK_CAMERA,
	shadows_enabled: bool,
	shading: Floor_Shading,
) -> memory.Framebuffer {
	fb, fb_err := memory.framebuffer_init(width, height)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	shadow := shadow_map_init()
	defer shadow_map_destroy(&shadow)
	prepared: [dynamic]Prepared_Triangle
	defer delete(prepared)
	ok := render_scene_pbr(
		&fb,
		mesh,
		textures,
		material,
		camera,
		&shadow,
		&prepared,
		shadows_enabled,
		shading,
	)
	testing.expect(t, ok, "render ok")
	return fb
}

// Renders the same scene through a 4-worker tiled renderer and expects
// bit-identical color and depth to the serial frame.
@(private = "file")
expect_tiled_matches_serial :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	textures: ^Pbr_Scene_Textures,
	material: pbr.Material,
	width, height: int,
	camera: FREE_LOOK_CAMERA,
	shadows_enabled: bool,
	shading: Floor_Shading,
	serial: ^memory.Framebuffer,
) {
	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 4))
	defer tile_renderer_destroy(&renderer)

	tiled, tiled_err := memory.framebuffer_init(width, height)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled)
	testing.expect(
		t,
		render_scene_tiled(
			&tiled,
			mesh,
			textures,
			material,
			camera,
			&renderer.state,
			shadows_enabled,
			shading,
		),
		"tiled render ok",
	)
	testing.expect(t, slice.equal(tiled.color, serial.color), "tiled color parity")
	testing.expect(t, slice.equal(tiled.depth, serial.depth), "tiled depth parity")
}

@(test)
test_pbr_clearcoat_adds_specular_lobe :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	uncoated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.3,
	}
	coated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.3,
		clearcoat            = 1,
		clearcoat_roughness  = 0.3,
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		uncoated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)
	coated_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&coated_frame)
	testing.expect(t, !slice.equal(coated_frame.color, plain.color), "coat must add a lobe")

	again := render_pbr_anchor(t, &mesh, &textures, coated, 96, 80, PBR_ANCHOR_CAMERA, true, .Pbr)
	defer memory.framebuffer_destroy(&again)
	testing.expect(t, slice.equal(again.color, coated_frame.color), "coat must be deterministic")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
		&coated_frame,
	)
}

@(test)
test_pbr_coat_ibl_responds_to_coat_roughness :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, assets.Asset_Error.None)
	defer assets.loaded_pbr_material_destroy(&loaded)
	testing.expect(t, loaded.has_environment, "demo material must bundle an environment")

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base        = &base,
		environment = &loaded.environment,
	}
	uncoated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.55,
		env_specular_scale   = 1,
	}
	coated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.55,
		env_specular_scale   = 1,
		clearcoat            = 1,
		clearcoat_roughness  = 0.3,
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		uncoated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)
	coated_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&coated_frame)
	testing.expect(t, !slice.equal(coated_frame.color, plain.color), "coat IBL must move pixels")

	again := render_pbr_anchor(t, &mesh, &textures, coated, 96, 80, PBR_ANCHOR_CAMERA, true, .Pbr)
	defer memory.framebuffer_destroy(&again)
	testing.expect(t, slice.equal(again.color, coated_frame.color), "coat must be deterministic")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
		&coated_frame,
	)
}

@(test)
test_pbr_mr_texture_modulates_per_texel :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer memory.texture_destroy(&base)
	// G = roughness, B = metallic; R/A ignored.
	rough_dielectric := make_pbr_test_texture(t, 0xFF00FF00, .Encoded_Bytes)
	defer memory.texture_destroy(&rough_dielectric)
	smooth_metal := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer memory.texture_destroy(&smooth_metal)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		metallic             = 1,
		perceptual_roughness = 1,
	}

	rough_textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &rough_dielectric,
	}
	metal_textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &smooth_metal,
	}
	serial_rough := render_pbr_anchor(
		t,
		&mesh,
		&rough_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&serial_rough)
	serial_metal := render_pbr_anchor(
		t,
		&mesh,
		&metal_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&serial_metal)
	testing.expect(t, !slice.equal(serial_rough.color, serial_metal.color), "mr must modulate")

	// G=0 selects zero roughness: factors with roughness 0 and no map agree.
	equivalent := factors
	equivalent.perceptual_roughness = 0
	bare := Pbr_Scene_Textures {
		base = &base,
	}
	reference := render_pbr_anchor(
		t,
		&mesh,
		&bare,
		equivalent,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&reference)
	testing.expect(
		t,
		slice.equal(reference.color, serial_metal.color),
		"rough 0 matches smooth metal",
	)
	testing.expect(
		t,
		slice.equal(reference.depth, serial_metal.depth),
		"rough 0 matches smooth metal",
	)

	expect_tiled_matches_serial(
		t,
		&mesh,
		&metal_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
		&serial_metal,
	)
	// Data textures must stay linear: an sRGB or empty mr map is rejected.
	srgb_mr := make_pbr_test_texture(t, 0xFF0000FF, .Srgb)
	defer memory.texture_destroy(&srgb_mr)
	srgb_textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &srgb_mr,
	}
	fb, fb_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := shadow_map_init()
	defer shadow_map_destroy(&shadow)
	prepared: [dynamic]Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!render_scene_pbr(
			&fb,
			&mesh,
			&srgb_textures,
			factors,
			PBR_ANCHOR_CAMERA,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"sRGB mr must be rejected",
	)
	empty := memory.Texture2D{}
	empty_textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &empty,
	}
	testing.expect(
		t,
		!render_scene_pbr(
			&fb,
			&mesh,
			&empty_textures,
			factors,
			PBR_ANCHOR_CAMERA,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"empty mr must be rejected",
	)
}

@(test)
test_pbr_preserves_fill_under_shadows :: proc(t: ^testing.T) {
	texture := make_pbr_test_texture(t, 0xFF808080, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	white_dielectric := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	face_camera := FREE_LOOK_CAMERA {
		position = {0, 3, 4},
	}
	face_camera.pitch = -math.atan2(f32(3), f32(4))

	face_on := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&face_on)
	face_frame := render_pbr_anchor(
		t,
		&face_on,
		&textures,
		white_dielectric,
		64,
		64,
		face_camera,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&face_frame)
	testing.expect_value(t, face_frame.color[32 * 64 + 32], u32(0xFF646464))

	shadow_scene := make_test_shadow_scene()
	defer assets.mesh_destroy(&shadow_scene)
	with_shadows := render_pbr_anchor(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_camera,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&with_shadows)
	without_shadows := render_pbr_anchor(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_camera,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&without_shadows)
	changed := 0
	for y in 0 ..< 64 {
		for x in 0 ..< 64 {
			if with_shadows.depth[y * 64 + x] > 0 &&
			   with_shadows.color[y * 64 + x] != without_shadows.color[y * 64 + x] {
				changed += 1
				testing.expect(
					t,
					with_shadows.color[y * 64 + x] < without_shadows.color[y * 64 + x],
					"shadow must darken",
				)
			}
		}
	}
	testing.expect(t, changed > 20, "shadows must cover pixels")
	expect_tiled_matches_serial(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_camera,
		true,
		.Pbr,
		&with_shadows,
	)
}

@(test)
test_double_sided_shadow_serial :: proc(t: ^testing.T) {
	mesh := make_test_shadow_scene()
	defer assets.mesh_destroy(&mesh)
	// Occluder becomes back-facing only (reversed winding pair).
	resize(&mesh.indices, 12)
	mesh.indices[6] = 3
	mesh.indices[7] = 5
	mesh.indices[8] = 4
	mesh.indices[9] = 3
	mesh.indices[10] = 6
	mesh.indices[11] = 5

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	double_sided := plain
	double_sided.double_sided = true

	face_camera := FREE_LOOK_CAMERA {
		position = {0, 3, 4},
	}
	face_camera.pitch = -math.atan2(f32(3), f32(4))

	count_darkened :: proc(with_s, without_s: ^memory.Framebuffer) -> (int, bool) {
		changed := 0
		all_darker := true
		for y in 0 ..< 64 {
			for x in 0 ..< 64 {
				if with_s.depth[y * 64 + x] > 0 &&
				   with_s.color[y * 64 + x] != without_s.color[y * 64 + x] {
					changed += 1
					if with_s.color[y * 64 + x] >= without_s.color[y * 64 + x] {
						all_darker = false
					}
				}
			}
		}
		return changed, all_darker
	}

	plain_shadow := render_pbr_anchor(t, &mesh, &textures, plain, 64, 64, face_camera, true, .Pbr)
	defer memory.framebuffer_destroy(&plain_shadow)
	plain_lit := render_pbr_anchor(t, &mesh, &textures, plain, 64, 64, face_camera, false, .Pbr)
	defer memory.framebuffer_destroy(&plain_lit)
	ds_shadow := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		double_sided,
		64,
		64,
		face_camera,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&ds_shadow)
	ds_lit := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		double_sided,
		64,
		64,
		face_camera,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&ds_lit)

	plain_changed, _ := count_darkened(&plain_shadow, &plain_lit)
	testing.expect_value(t, plain_changed, 0)
	ds_changed, ds_all_darker := count_darkened(&ds_shadow, &ds_lit)
	testing.expect(t, ds_changed > 20, "double-sided backface occluder casts shadow")
	testing.expect(t, ds_all_darker, "double-sided shadow darkens")
}

@(test)
test_pbr_normal_map_perturbs_shaded_result :: proc(t: ^testing.T) {
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer memory.texture_destroy(&base)
	normal_map := make_pbr_test_texture(t, 0xFFFF8080, .Encoded_Bytes)
	defer memory.texture_destroy(&normal_map)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, camera, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := Pbr_Scene_Textures {
		base       = &base,
		normal_map = &normal_map,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, camera, true, .Pbr)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, !slice.equal(mapped.color, plain.color), "tilted map must steer light")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&mapped_textures,
		factors,
		64,
		64,
		camera,
		true,
		.Pbr,
		&mapped,
	)

	// An sRGB or empty normal map is rejected, mirroring the mr contract.
	srgb_normal := make_pbr_test_texture(t, 0xFFFF8080, .Srgb)
	defer memory.texture_destroy(&srgb_normal)
	srgb_textures := Pbr_Scene_Textures {
		base       = &base,
		normal_map = &srgb_normal,
	}
	fb, fb_err := memory.framebuffer_init(64, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := shadow_map_init()
	defer shadow_map_destroy(&shadow)
	prepared: [dynamic]Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!render_scene_pbr(
			&fb,
			&mesh,
			&srgb_textures,
			factors,
			camera,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"sRGB normal map must be rejected",
	)
	empty := memory.Texture2D{}
	empty_textures := Pbr_Scene_Textures {
		base       = &base,
		normal_map = &empty,
	}
	testing.expect(
		t,
		!render_scene_pbr(
			&fb,
			&mesh,
			&empty_textures,
			factors,
			camera,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"empty normal map must be rejected",
	)
}

@(test)
test_pbr_flat_environment_reproduces_unmapped :: proc(t: ^testing.T) {
	// A uniform 102-gray map decodes to exactly 0.4, so with specular
	// disabled the diffuse irradiance term matches the legacy ambient fill
	// bit-for-bit.
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer memory.texture_destroy(&base)
	irradiance := make_pbr_test_texture(t, 0xFF666666, .Encoded_Bytes)
	defer memory.texture_destroy(&irradiance)
	spec_storage := [1]u32{0xFF000000}
	specular_image := memory.Authored_Image {
		width  = 1,
		height = 1,
		pixels = spec_storage[:],
	}
	specular, specular_err := memory.texture_init_authored(
		[]memory.Authored_Image{specular_image},
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, specular_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&specular)
	environment := assets.Ibl_Environment {
		irradiance = irradiance,
		specular   = specular,
	}
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&mesh)
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, camera, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := Pbr_Scene_Textures {
		base        = &base,
		environment = &environment,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, camera, true, .Pbr)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, slice.equal(mapped.color, plain.color), "flat env matches ambient fill")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "flat env matches ambient fill")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&mapped_textures,
		factors,
		64,
		64,
		camera,
		true,
		.Pbr,
		&plain,
	)
}

@(test)
test_flat_normal_map_reproduces_unmapped :: proc(t: ^testing.T) {
	// A (128, 128, 255) map decodes to (0.0039, 0.0039, 1.0), so the
	// perturbed normal rounds exactly as without the map: bit-for-bit.
	texture := make_pbr_test_texture(t, 0xFF336699, .Encoded_Bytes)
	defer memory.texture_destroy(&texture)
	normal_map := make_pbr_test_texture(t, 0xFF8080FF, .Encoded_Bytes)
	defer memory.texture_destroy(&normal_map)
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&mesh)
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture},
		{},
		64,
		64,
		camera,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&plain)
	mapped := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		camera,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, slice.equal(mapped.color, plain.color), "flat map matches unmapped")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "flat map matches unmapped")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		camera,
		true,
		.Diffuse,
		&plain,
	)
}

@(private = "file")
make_color_tint_triangle :: proc(tint: vmath.Vec4) -> assets.Mesh {
	mesh := assets.Mesh{}
	append(&mesh.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&mesh.normals, {0, 0, 1}, {0, 0, 1}, {0, 0, 1})
	append(&mesh.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&mesh.colors, tint, tint, tint)
	append(&mesh.indices, 0, 1, 2, 0, 2, 1)
	return mesh
}

@(test)
test_vertex_color_tints_diffuse :: proc(t: ^testing.T) {
	red_mesh := make_color_tint_triangle({1, 0, 0, 1})
	defer assets.mesh_destroy(&red_mesh)
	white_mesh := make_color_tint_triangle({1, 1, 1, 1})
	defer assets.mesh_destroy(&white_mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	red := render_pbr_anchor(
		t,
		&red_mesh,
		&textures,
		{},
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&red)
	white := render_pbr_anchor(
		t,
		&white_mesh,
		&textures,
		{},
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&white)

	red_pixel := red.color[32 * 64 + 32]
	white_pixel := white.color[32 * 64 + 32]
	testing.expect(t, red_pixel != white_pixel, "vertex color changes diffuse output")
	testing.expect_value(t, (red_pixel >> 16) & 0xFF > 0, true)
	testing.expect_value(t, (red_pixel >> 8) & 0xFF, u32(0))
	testing.expect_value(t, red_pixel & 0xFF, u32(0))
	testing.expect_value(t, (white_pixel >> 8) & 0xFF > 0, true)
}

@(test)
test_vertex_color_tints_pbr :: proc(t: ^testing.T) {
	red_mesh := make_color_tint_triangle({1, 0, 0, 1})
	defer assets.mesh_destroy(&red_mesh)
	white_mesh := make_color_tint_triangle({1, 1, 1, 1})
	defer assets.mesh_destroy(&white_mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}

	red := render_pbr_anchor(
		t,
		&red_mesh,
		&textures,
		material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&red)
	white := render_pbr_anchor(
		t,
		&white_mesh,
		&textures,
		material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&white)

	red_pixel := red.color[32 * 64 + 32]
	white_pixel := white.color[32 * 64 + 32]
	testing.expect(t, red_pixel != white_pixel, "vertex color changes pbr output")
	testing.expect(
		t,
		((red_pixel >> 16) & 0xFF) > ((red_pixel >> 8) & 0xFF),
		"red dominates green",
	)
	testing.expect(t, ((red_pixel >> 16) & 0xFF) > (red_pixel & 0xFF), "red dominates blue")
}

@(test)
test_emissive_factor_adds_red :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	glowing := plain
	glowing.emissive = {1, 0, 0}

	control := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&control)
	emissive_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		glowing,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&emissive_frame)

	control_pixel := control.color[32 * 64 + 32]
	emissive_pixel := emissive_frame.color[32 * 64 + 32]
	testing.expect(
		t,
		((emissive_pixel >> 16) & 0xFF) > ((control_pixel >> 16) & 0xFF),
		"emissive raises red channel",
	)
	testing.expect_value(t, (emissive_pixel >> 8) & 0xFF, (control_pixel >> 8) & 0xFF)
	testing.expect_value(t, emissive_pixel & 0xFF, control_pixel & 0xFF)
}

@(test)
test_occlusion_darkens_indirect :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	occlusion := make_pbr_test_texture(t, 0xFF000000, .Encoded_Bytes)
	defer memory.texture_destroy(&occlusion)

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	occluded := plain
	occluded.occlusion_strength = 1

	control := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture},
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&control)
	ao_frame := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture, occlusion = &occlusion},
		occluded,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&ao_frame)
	zero_frame := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &texture, occlusion = &occlusion},
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&zero_frame)

	control_pixel := control.color[32 * 64 + 32]
	ao_pixel := ao_frame.color[32 * 64 + 32]
	zero_pixel := zero_frame.color[32 * 64 + 32]
	testing.expect(
		t,
		((ao_pixel >> 8) & 0xFF) < ((control_pixel >> 8) & 0xFF),
		"occlusion darkens indirect green channel",
	)
	testing.expect_value(t, zero_pixel, control_pixel)
}

@(test)
test_free_look_movement_speed_scales_with_focus :: proc(t: ^testing.T) {
	near := FREE_LOOK_CAMERA {
		position  = {0, 0, 0.1},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(free_look_movement_speed(near) - 0.08) < 1e-6, "sub-unit focus speed")

	far := FREE_LOOK_CAMERA {
		position  = {0, 0, 2},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(free_look_movement_speed(far) - 1.6) < 1e-6, "unit-scale focus speed")

	legacy := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}
	testing.expect(t, abs(free_look_movement_speed(legacy) - 2.8) < 1e-6, "legacy clamp unchanged")

	// Held-W simulation at Avocado scale: 120 steps of 1/60 s must not
	// tunnel through the focus plane (the old 2.5 u/s floor crossed the
	// 0.065 framed distance in about two frames).
	cam := FREE_LOOK_CAMERA {
		position  = {0, 0.031, 0.065},
		focus     = {0, 0.031, 0},
		has_focus = true,
	}
	previous_z := cam.position.z
	for _ in 0 ..< 120 {
		step := free_look_movement_speed(cam) * (1.0 / 60.0)
		cam.position.z -= step
		testing.expect(t, cam.position.z < previous_z, "held W keeps approaching")
		previous_z = cam.position.z
	}
	testing.expect(t, cam.position.z > 0.005, "held W does not tunnel through subject")
}

@(test)
test_double_sided_renders_backface :: proc(t: ^testing.T) {
	front_mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&front_mesh)
	back_mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&back_mesh)
	resize(&back_mesh.indices, 3)
	back_mesh.indices[0] = 0
	back_mesh.indices[1] = 2
	back_mesh.indices[2] = 1

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	double_sided := plain
	double_sided.double_sided = true

	single := render_pbr_anchor(
		t,
		&back_mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&single)
	double_frame := render_pbr_anchor(
		t,
		&back_mesh,
		&textures,
		double_sided,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&double_frame)
	front := render_pbr_anchor(
		t,
		&front_mesh,
		&textures,
		double_sided,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&front)

	single_pixel := single.color[32 * 64 + 32]
	double_pixel := double_frame.color[32 * 64 + 32]
	front_pixel := front.color[32 * 64 + 32]
	testing.expect_value(t, single_pixel, SCENE_CLEAR_COLOR)
	testing.expect(t, double_pixel != SCENE_CLEAR_COLOR, "double-sided renders backface")
	testing.expect(t, double_pixel != front_pixel, "flipped normal shades differently")
}

@(test)
test_alpha_cutoff_discards_in_pbr_and_diffuse :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	transparent := make_pbr_test_texture(t, 0x00FFFFFF, .Srgb)
	defer memory.texture_destroy(&transparent)
	opaque := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&opaque)

	mask_material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
		alpha                = 1,
		alpha_cutoff         = 0.5,
		alpha_mode           = .Mask,
	}

	pbr_clear := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &transparent},
		mask_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&pbr_clear)
	testing.expect_value(t, pbr_clear.color[32 * 64 + 32], SCENE_CLEAR_COLOR)

	pbr_opaque := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &opaque},
		mask_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&pbr_opaque)
	testing.expect(t, pbr_opaque.color[32 * 64 + 32] != SCENE_CLEAR_COLOR, "opaque alpha kept")

	diffuse_clear := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &transparent},
		mask_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&diffuse_clear)
	testing.expect_value(t, diffuse_clear.color[32 * 64 + 32], SCENE_CLEAR_COLOR)
}

@(test)
test_alpha_blend_stacks_over_clear :: proc(t: ^testing.T) {
	single := assets.Mesh{}
	defer assets.mesh_destroy(&single)
	append(&single.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&single.normals, {0, 0, 1}, {0, 0, 1}, {0, 0, 1})
	append(&single.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&single.indices, 0, 1, 2)

	double := assets.Mesh{}
	defer assets.mesh_destroy(&double)
	append(
		&double.positions,
		{-1, -1, 0},
		{1, -1, 0},
		{0, 1, 0},
		{-0.9, -0.9, 0.5},
		{0.9, -0.9, 0.5},
		{0, 0.9, 0.5},
	)
	append(&double.normals, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1})
	append(&double.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&double.indices, 0, 1, 2, 3, 4, 5)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}
	blend_half := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
		alpha                = 0.5,
		alpha_cutoff         = 0.5,
		alpha_mode           = .Blend,
	}
	blend_zero := blend_half
	blend_zero.alpha = 0

	center_red :: proc(fb: ^memory.Framebuffer) -> int {
		return int((fb.color[32 * 64 + 32] >> 16) & 0xFF)
	}
	clear_red := int((SCENE_CLEAR_COLOR >> 16) & 0xFF)

	shadings := [2]Floor_Shading{Floor_Shading.Pbr, Floor_Shading.Diffuse}
	for shading in shadings {
		single_frame := render_pbr_anchor(
			t,
			&single,
			&textures,
			blend_half,
			64,
			64,
			PBR_ANCHOR_CAMERA,
			false,
			shading,
		)
		defer memory.framebuffer_destroy(&single_frame)
		double_frame := render_pbr_anchor(
			t,
			&double,
			&textures,
			blend_half,
			64,
			64,
			PBR_ANCHOR_CAMERA,
			false,
			shading,
		)
		defer memory.framebuffer_destroy(&double_frame)
		testing.expect(
			t,
			center_red(&double_frame) > center_red(&single_frame),
			"second blend layer brightens",
		)
		testing.expect(
			t,
			center_red(&single_frame) > clear_red,
			"single blend brightens clear color",
		)
	}

	zero_frame := render_pbr_anchor(
		t,
		&double,
		&textures,
		blend_zero,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&zero_frame)
	testing.expect_value(t, zero_frame.color[32 * 64 + 32], SCENE_CLEAR_COLOR)

	// HDR plane: same stacking in linear space via the tiled path.
	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	renderer.state.use_deferred_shading = false

	hdr_single, hdr_single_err := memory.framebuffer_init_ex(64, 64, true)
	testing.expect_value(t, hdr_single_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&hdr_single)
	testing.expect(
		t,
		render_scene_tiled(
			&hdr_single,
			&single,
			&textures,
			blend_half,
			PBR_ANCHOR_CAMERA,
			&renderer.state,
			false,
			.Pbr,
		),
		"hdr single render ok",
	)
	single_hdr := hdr_single.hdr[(32 * 64 + 32) * 3]

	hdr_double, hdr_double_err := memory.framebuffer_init_ex(64, 64, true)
	testing.expect_value(t, hdr_double_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&hdr_double)
	testing.expect(
		t,
		render_scene_tiled(
			&hdr_double,
			&double,
			&textures,
			blend_half,
			PBR_ANCHOR_CAMERA,
			&renderer.state,
			false,
			.Pbr,
		),
		"hdr double render ok",
	)
	double_hdr := hdr_double.hdr[(32 * 64 + 32) * 3]
	testing.expect(t, single_hdr > 0, "hdr blend writes over black")
	testing.expect(t, double_hdr > single_hdr, "hdr second layer brightens")
}

@(test)
test_texcoord_selects_uv1_for_base :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
	}

	append(&mesh.uv1s, {0.75, 0}, {0.75, 0}, {0.75, 0})
	texture, texture_err := memory.texture_init(
		2,
		1,
		[]u32{0xFFFFFFFF, 0xFF000000},
		.Row_Major,
		.Srgb,
	)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	uv1_material := plain
	uv1_material.base_texcoord = 1

	uv0_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&uv0_frame)
	uv1_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		uv1_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&uv1_frame)

	uv0_red := int((uv0_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	uv1_red := int((uv1_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	testing.expect(t, uv1_red < uv0_red, "texcoord 1 samples the black texel")
}

@(test)
test_uv_transform_offsets_base_sampling :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
	}

	texture, texture_err := memory.texture_init(
		2,
		1,
		[]u32{0xFFFFFFFF, 0xFF000000},
		.Row_Major,
		.Srgb,
	)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	transformed := plain
	transformed.base_transform = {
		offset   = {0.5, 0},
		rotation = 0,
		scale    = {1, 1},
	}

	identity_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&identity_frame)
	offset_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		transformed,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&offset_frame)

	identity_red := int((identity_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	offset_red := int((offset_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	testing.expect(t, offset_red < identity_red, "uv offset moves sampling to the black texel")
}

@(test)
test_clearcoat_texture_modulates_direct :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	coat_black := make_pbr_test_texture(t, 0xFF000000, .Encoded_Bytes)
	defer memory.texture_destroy(&coat_black)
	coat_blue := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer memory.texture_destroy(&coat_blue)

	coat_material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
		clearcoat            = 1,
		clearcoat_roughness  = 0.5,
	}
	control_material := coat_material
	control_material.clearcoat = 0

	control := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &base},
		control_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&control)
	black_frame := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &base, clearcoat = &coat_black},
		coat_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&black_frame)
	blue_frame := render_pbr_anchor(
		t,
		&mesh,
		&Pbr_Scene_Textures{base = &base, clearcoat = &coat_blue},
		coat_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&blue_frame)

	testing.expect_value(t, black_frame.color[32 * 64 + 32], control.color[32 * 64 + 32])
	differs := false
	for i in 0 ..< len(control.color) {
		if blue_frame.color[i] != control.color[i] {
			differs = true
			break
		}
	}
	testing.expect(t, differs, "clearcoat texture B=255 adds coat specular")
}

@(test)
test_specular_factor_scales_dielectric :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	full_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.1,
		specular_factor      = 1,
	}
	quarter_mat := full_mat
	quarter_mat.specular_factor = 0.25

	full := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		full_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&full)
	quarter := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		quarter_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&quarter)

	differs := false
	peak_index := 0
	peak_red: u32 = 0
	for i in 0 ..< len(full.color) {
		if quarter.color[i] != full.color[i] {
			differs = true
		}
		red := (full.color[i] >> 16) & 0xFF
		if red > peak_red {
			peak_red = red
			peak_index = i
		}
	}
	testing.expect(t, differs, "specular factor changes dielectric highlight")
	shifts := [3]u32{16, 8, 0}
	for shift in shifts {
		testing.expect(
			t,
			(quarter.color[peak_index] >> shift) & 0xFF <=
			(full.color[peak_index] >> shift) & 0xFF,
			"quarter specular dims the highlight peak",
		)
	}
}

@(test)
test_ior_one_removes_dielectric_specular :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	default_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.1,
	}
	no_f0_mat := default_mat
	no_f0_mat.ior = 1

	lit := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		default_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&lit)
	dark := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		no_f0_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&dark)

	differs := false
	peak_index := 0
	peak_red: u32 = 0
	for i in 0 ..< len(lit.color) {
		if dark.color[i] != lit.color[i] {
			differs = true
		}
		red := (lit.color[i] >> 16) & 0xFF
		if red > peak_red {
			peak_red = red
			peak_index = i
		}
	}
	testing.expect(t, differs, "ior 1 changes dielectric highlight")
	shifts := [3]u32{16, 8, 0}
	for shift in shifts {
		testing.expect(
			t,
			(dark.color[peak_index] >> shift) & 0xFF <= (lit.color[peak_index] >> shift) & 0xFF,
			"ior 1 dims the highlight peak",
		)
	}
}

@(test)
test_sheen_adds_lobe :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.5,
	}
	sheen_mat := plain_mat
	sheen_mat.sheen_color_factor = {1, 1, 1}
	sheen_mat.sheen_roughness_factor = 0.5

	plain := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)
	sheen := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		sheen_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&sheen)

	differs := false
	for i in 0 ..< len(plain.color) {
		if plain.color[i] != sheen.color[i] {
			differs = true
			break
		}
	}
	testing.expect(t, differs, "sheen lobe changes shading")
}

@(test)
test_unlit_ignores_lighting :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	a_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.1,
		unlit                = true,
	}
	b_mat := pbr.Material {
		base_color           = {1, 1, 1},
		metallic             = 1,
		perceptual_roughness = 1,
		env_specular_scale   = 0,
		unlit                = true,
	}
	c_mat := a_mat
	c_mat.unlit = false
	a_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		a_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&a_frame)
	b_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		b_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&b_frame)
	c_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		c_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&c_frame)

	same_ab := true
	differs_ac := false
	for i in 0 ..< len(a_frame.color) {
		if a_frame.color[i] != b_frame.color[i] {
			same_ab = false
		}
		if a_frame.color[i] != c_frame.color[i] {
			differs_ac = true
		}
	}
	testing.expect(t, same_ab, "unlit output independent of lighting inputs")
	testing.expect(t, differs_ac, "unlit output differs from lit shading")
}

@(test)
test_punctual_lights :: proc(t: ^testing.T) {
	testing.expect_value(t, punctual_attenuation(2, 0), f32(0.25))
	testing.expect_value(t, punctual_attenuation(7, 7), f32(0))
	testing.expect_value(t, spot_cone_falloff(1, f32(math.cos(0.25)), f32(math.cos(1.0))), f32(1))
	testing.expect_value(
		t,
		spot_cone_falloff(f32(math.cos(1.0)), f32(math.cos(0.25)), f32(math.cos(1.0))),
		f32(0),
	)

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	plain_textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(
		t,
		&mesh,
		&plain_textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)

	dir_light := assets.Gltf_Light {
		kind      = .Directional,
		color     = {1, 1, 1},
		intensity = 0.6,
		direction = vmath.normalize(vmath.Vec3{0, -3, -4}),
	}
	dir_lights := [1]assets.Gltf_Light{dir_light}
	dir_textures := Pbr_Scene_Textures {
		base   = &base,
		lights = dir_lights[:],
	}
	dir_frame := render_pbr_anchor(
		t,
		&mesh,
		&dir_textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&dir_frame)

	point_lights := [2]assets.Gltf_Light {
		dir_light,
		{kind = .Point, color = {1, 1, 1}, intensity = 100, position = {0, 5, 0}},
	}
	point_textures := Pbr_Scene_Textures {
		base   = &base,
		lights = point_lights[:],
	}
	point_frame := render_pbr_anchor(
		t,
		&mesh,
		&point_textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&point_frame)

	same_as_plain := true
	differs_point := false
	for i in 0 ..< len(plain.color) {
		if plain.color[i] != dir_frame.color[i] {
			same_as_plain = false
		}
		if plain.color[i] != point_frame.color[i] {
			differs_point = true
		}
	}
	testing.expect(t, same_as_plain, "matching directional reproduces the default sun")
	testing.expect(t, differs_point, "point light changes the frame")
}

@(test)
test_transmission_samples_opaque_pass :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	plain_textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(
		t,
		&mesh,
		&plain_textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)

	trans_tex, tex_ok := make_transmission_texture(&plain)
	testing.expect(t, tex_ok, "transmission texture built")
	defer memory.texture_destroy(&trans_tex)

	trans_mat := plain_mat
	trans_mat.transmission = 1
	trans_textures := Pbr_Scene_Textures {
		base         = &base,
		transmission = &trans_tex,
	}
	trans := render_pbr_anchor(
		t,
		&mesh,
		&trans_textures,
		trans_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&trans)

	nil_textures := Pbr_Scene_Textures {
		base = &base,
	}
	guarded := render_pbr_anchor(
		t,
		&mesh,
		&nil_textures,
		trans_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&guarded)

	differs := false
	same_as_plain := true
	for i in 0 ..< len(plain.color) {
		if plain.color[i] != trans.color[i] {
			differs = true
		}
		if plain.color[i] != guarded.color[i] {
			same_as_plain = false
		}
	}
	testing.expect(t, differs, "transmission samples the opaque pass")
	testing.expect(t, same_as_plain, "nil transmission texture renders opaque")
}

@(test)
test_iridescence_changes_highlight :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	irid_mat := plain_mat
	irid_mat.iridescence = 1
	irid_mat.iridescence_ior = 1.3
	irid_mat.iridescence_thickness_maximum = 400

	plain := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)
	irid := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		irid_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&irid)

	differs := false
	for i in 0 ..< len(plain.color) {
		if plain.color[i] != irid.color[i] {
			differs = true
			break
		}
	}
	testing.expect(t, differs, "iridescence changes the highlight")
}

@(test)
test_anisotropy_changes_highlight :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer memory.texture_destroy(&base)
	textures := Pbr_Scene_Textures {
		base = &base,
	}
	iso_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	aniso_mat := iso_mat
	aniso_mat.anisotropy = 1

	iso := render_pbr_anchor(t, &mesh, &textures, iso_mat, 64, 64, PBR_ANCHOR_CAMERA, false, .Pbr)
	defer memory.framebuffer_destroy(&iso)
	aniso := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		aniso_mat,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&aniso)

	differs := false
	for i in 0 ..< len(iso.color) {
		if iso.color[i] != aniso.color[i] {
			differs = true
			break
		}
	}
	testing.expect(t, differs, "anisotropy changes the highlight")
}

@(test)
test_free_look_camera_from_forward :: proc(t: ^testing.T) {
	cam := free_look_camera_from_forward({0, 0, 5}, {0, 0, -1}, 0.5, 0.1, 50)
	testing.expect_value(t, cam.yaw, f32(0))
	testing.expect_value(t, cam.pitch, f32(0))
	testing.expect_value(t, cam.focus, vmath.Vec3{0, 0, 4})
	testing.expect(t, cam.has_focus, "authored camera has focus")
	testing.expect_value(t, cam.fov_y, f32(0.5))
	testing.expect_value(t, cam.near_plane, f32(0.1))
	testing.expect_value(t, cam.far_plane, f32(50))

	left := free_look_camera_from_forward({0, 0, 0}, {-1, 0, 0}, 0, 0, 0)
	testing.expect(t, abs(left.yaw - (-1.5707964)) < 1e-6, "forward -X yaw")

	up := free_look_camera_from_forward({0, 0, 0}, {0, 1, 0}, 0, 0, 0)
	testing.expect(t, abs(up.pitch - 1.5707964) < 1e-6, "forward +Y pitch")
}
