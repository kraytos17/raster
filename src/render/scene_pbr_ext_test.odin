package render

import "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import tx "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"
@(test)
test_pbr_clearcoat_adds_specular_lobe :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
test_specular_factor_scales_dielectric :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
	testing.expect_value(t, floor.punctual_attenuation(2, 0), f32(0.25))
	testing.expect_value(t, floor.punctual_attenuation(7, 7), f32(0))
	testing.expect_value(
		t,
		floor.spot_cone_falloff(1, f32(math.cos(0.25)), f32(math.cos(1.0))),
		f32(1),
	)
	testing.expect_value(
		t,
		floor.spot_cone_falloff(f32(math.cos(1.0)), f32(math.cos(0.25)), f32(math.cos(1.0))),
		f32(0),
	)

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer tx.destroy(&base)
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	plain_textures := tiled.Pbr_Scene_Textures {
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

	dir_light := gltf.Light {
		kind      = .Directional,
		color     = {1, 1, 1},
		intensity = 0.6,
		direction = vmath.normalize(vmath.Vec3{0, -3, -4}),
	}
	dir_lights := [1]gltf.Light{dir_light}
	dir_textures := tiled.Pbr_Scene_Textures {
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

	point_lights := [2]gltf.Light {
		dir_light,
		{kind = .Point, color = {1, 1, 1}, intensity = 100, position = {0, 5, 0}},
	}
	point_textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	plain_mat := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.25,
	}
	plain_textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&trans_tex)

	trans_mat := plain_mat
	trans_mat.transmission = 1
	trans_textures := tiled.Pbr_Scene_Textures {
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

	nil_textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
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
test_pbr_mr_texture_modulates_per_texel :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer tx.destroy(&base)
	// G = roughness, B = metallic; R/A ignored.
	rough_dielectric := make_pbr_test_texture(t, 0xFF00FF00, .Encoded_Bytes)
	defer tx.destroy(&rough_dielectric)
	smooth_metal := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer tx.destroy(&smooth_metal)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		metallic             = 1,
		perceptual_roughness = 1,
	}

	rough_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &rough_dielectric,
	}
	metal_textures := tiled.Pbr_Scene_Textures {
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
	bare := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&srgb_mr)
	srgb_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &srgb_mr,
	}
	fb, fb_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!scene_pbr(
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
	empty := tx.Texture2D{}
	empty_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &empty,
	}
	testing.expect(
		t,
		!scene_pbr(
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
test_pbr_normal_map_perturbs_shaded_result :: proc(t: ^testing.T) {
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer tx.destroy(&base)
	normal_map := make_pbr_test_texture(t, 0xFFFF8080, .Encoded_Bytes)
	defer tx.destroy(&normal_map)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &normal_map,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, !slice.equal(mapped.color, plain.color), "tilted map must steer light")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&mapped_textures,
		factors,
		64,
		64,
		cam,
		true,
		.Pbr,
		&mapped,
	)

	// An sRGB or empty normal map is rejected, mirroring the mr contract.
	srgb_normal := make_pbr_test_texture(t, 0xFFFF8080, .Srgb)
	defer tx.destroy(&srgb_normal)
	srgb_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &srgb_normal,
	}
	fb, fb_err := memory.framebuffer_init(64, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!scene_pbr(&fb, &mesh, &srgb_textures, factors, cam, &shadow, &prepared, true, .Pbr),
		"sRGB normal map must be rejected",
	)
	empty := tx.Texture2D{}
	empty_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &empty,
	}
	testing.expect(
		t,
		!scene_pbr(&fb, &mesh, &empty_textures, factors, cam, &shadow, &prepared, true, .Pbr),
		"empty normal map must be rejected",
	)
}

@(test)
test_pbr_flat_environment_reproduces_unmapped :: proc(t: ^testing.T) {
	// A uniform 102-gray map decodes to exactly 0.4, so with specular
	// disabled the diffuse irradiance term matches the legacy ambient fill
	// bit-for-bit.
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer tx.destroy(&base)
	irradiance := make_pbr_test_texture(t, 0xFF666666, .Encoded_Bytes)
	defer tx.destroy(&irradiance)
	spec_storage := [1]u32{0xFF000000}
	specular_image := tx.Authored_Image {
		width  = 1,
		height = 1,
		pixels = spec_storage[:],
	}
	specular, specular_err := tx.init_authored(
		[]tx.Authored_Image{specular_image},
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, specular_err, tx.Error.None)
	defer tx.destroy(&specular)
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
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := tiled.Pbr_Scene_Textures {
		base        = &base,
		environment = &environment,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, cam, true, .Pbr)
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
		cam,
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
	defer tx.destroy(&texture)
	normal_map := make_pbr_test_texture(t, 0xFF8080FF, .Encoded_Bytes)
	defer tx.destroy(&normal_map)
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&mesh)
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&plain)
	mapped := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, slice.equal(mapped.color, plain.color), "flat map matches unmapped")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "flat map matches unmapped")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
		&plain,
	)
}

@(test)
test_texcoord_selects_uv1_for_base :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
	}

	append(&mesh.uv1s, {0.75, 0}, {0.75, 0}, {0.75, 0})
	texture, texture_err := tx.init(2, 1, []u32{0xFFFFFFFF, 0xFF000000}, .Row_Major, .Srgb)
	testing.expect_value(t, texture_err, tx.Error.None)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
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

	texture, texture_err := tx.init(2, 1, []u32{0xFFFFFFFF, 0xFF000000}, .Row_Major, .Srgb)
	testing.expect_value(t, texture_err, tx.Error.None)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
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
	defer tx.destroy(&base)
	coat_black := make_pbr_test_texture(t, 0xFF000000, .Encoded_Bytes)
	defer tx.destroy(&coat_black)
	coat_blue := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer tx.destroy(&coat_blue)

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
		&tiled.Pbr_Scene_Textures{base = &base},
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
		&tiled.Pbr_Scene_Textures{base = &base, clearcoat = &coat_black},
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
		&tiled.Pbr_Scene_Textures{base = &base, clearcoat = &coat_blue},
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
