package render

import "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"
@(test)
test_pbr_clearcoat_adds_specular_lobe :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
	defer texture.destroy(&trans_tex)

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
	defer texture.destroy(&base)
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
	defer texture.destroy(&base)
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
