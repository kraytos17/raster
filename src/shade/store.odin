package shade

import "core:simd"
import colors "src:color"
import "src:pbr"
import "src:texture"
import "src:vmath"

// Where the pixels of one quad go.
@(private)
Quad_Target :: struct {
	color:       []u32,
	hdr:         []f32,
	width, x, y: int,
	depth:       []f32, // set for alpha masks
	z:           [4]f32,
}

@(private)
shade_and_store_quad :: proc(
	target: Quad_Target,
	ctx: ^Pbr_Resolve_Ctx,
	surfaces: [4]Surface,
	sun_visibility: [4]f32,
	sampled_occlusion: [4]vmath.Vec3,
) {
	shader, visible, samples, base := ctx.shader, ctx.visible, ctx.samples, ctx.base
	surf_normals := ctx.surf_normals
	irradiance, env_specular, dfg, coat_light := gather_ibl_environment(
		shader,
		visible,
		samples,
		surf_normals,
		surfaces,
	)

	surfaces := surfaces
	occlusion: [4]f32
	for lane in 0 ..< 4 {
		occlusion[lane] = vmath.saturate(
			1 + (sampled_occlusion[lane].x - 1) * base.occlusion_strength,
		)
	}

	material := base^
	for lane in 0 ..< 4 {
		if visible & (1 << uint(lane)) == 0 {
			continue
		}

		surface := &surfaces[lane]
		if base.alpha_mode == .Mask && surface.alpha < base.alpha_cutoff {
			continue
		}

		apply_surface(&material, surface)
		shaded := shade_pbr(
			shader,
			material,
			samples[lane].position,
			surf_normals[lane],
			samples[lane].tangent,
			sun_visibility[lane],
			irradiance[lane],
			env_specular[lane],
			dfg[lane],
			coat_light[lane],
			occlusion[lane],
		)

		pixel := (target.y + (lane >> 1)) * target.width + target.x + (lane & 1)
		if target.depth != nil {
			target.depth[pixel] = target.z[lane]
		}
		store_pbr_pixel(target.color, target.hdr, pixel, base.alpha_mode, shaded, surface.alpha)
	}
}

// Writes one shaded pixel to the HDR plane, or encoded to `color` without one.
@(private)
store_pbr_pixel :: #force_inline proc(
	color: []u32,
	hdr: []f32,
	pixel: int,
	mode: pbr.Alpha_Mode,
	shaded: vmath.Vec3,
	a: f32,
) {
	if hdr != nil {
		index := pixel * 3
		if mode == .Blend {
			hdr[index] = shaded.x * a + hdr[index] * (1 - a)
			hdr[index + 1] = shaded.y * a + hdr[index + 1] * (1 - a)
			hdr[index + 2] = shaded.z * a + hdr[index + 2] * (1 - a)
		} else {
			hdr[index] = shaded.x
			hdr[index + 1] = shaded.y
			hdr[index + 2] = shaded.z
		}
		return
	}
	if mode == .Blend {
		// Blending needs the unquantized channels.
		sr := colors.from_linear(shaded.x) * 255
		sg := colors.from_linear(shaded.y) * 255
		sb := colors.from_linear(shaded.z) * 255
		dst := color[pixel]
		dr := f32((dst >> 16) & 0xFF)
		dg := f32((dst >> 8) & 0xFF)
		db := f32(dst & 0xFF)
		color[pixel] = colors.pack(
			{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
		)
	} else {
		color[pixel] =
			0xFF000000 |
			colors.encode_byte(shaded.x) << 16 |
			colors.encode_byte(shaded.y) << 8 |
			colors.encode_byte(shaded.z)
	}
}

// Textured PBR store for one or two quads of a draw, in SIMD lanes where the
// material allows. Two cost much less than twice one.
@(private)
store_pbr_quads :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quads: []Shading_Quad,
) {
	if pbr_core_eligible(shader, base) {
		store_pbr_quads8(color, hdr, width, shader, base, quads)
		return
	}
	for &quad in quads {
		store_pbr_quad_scalar(color, hdr, width, shader, base, &quad)
	}
}

// Covers every material, one pixel at a time: base/MR/normal RGB gathers,
// tangent-space perturb, per-lane resolve and shadow test, then IBL
// (irradiance, per-lane-LOD specular, coat lobe) and shade. The reference for
// store_pbr_quads8.
@(private)
store_pbr_quad_scalar :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quad: ^Shading_Quad,
) {
	samples := quad.samples
	textures := Quad_Textures {
		uvs         = {
			{simd.to_array(samples.uv.x), simd.to_array(samples.uv.y)},
			{simd.to_array(samples.uv1.x), simd.to_array(samples.uv1.y)},
		},
		derivatives = quad.derivatives,
	}

	pixels := unload_samples(samples)
	sampled_base := sample_slot_quad(
		&textures,
		shader.texture,
		shader.material.base_texcoord,
		&shader.material.base_transform,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_mr := sample_slot_quad(
		&textures,
		shader.metallic_roughness_texture,
		shader.material.mr_texcoord,
		&shader.material.mr_transform,
		{},
	)

	use_normal_map := shader.normal_map != nil
	sampled_normal := sample_slot_quad(
		&textures,
		shader.normal_map,
		shader.material.normal_texcoord,
		&shader.material.normal_transform,
		{},
	)
	sampled_emissive := sample_slot_quad(
		&textures,
		shader.emissive_texture,
		shader.material.emissive_texcoord,
		&shader.material.emissive_transform,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_occlusion := sample_slot_quad(
		&textures,
		shader.occlusion_texture,
		shader.material.occlusion_texcoord,
		&shader.material.occlusion_transform,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)

	sampled_alpha: [4]f32 = {1, 1, 1, 1}
	if shader.material.alpha_mode != .Opaque {
		set := 1 if shader.material.base_texcoord == 1 else 0
		uv := textures.uvs[set]
		apply_uv_transform(&uv[0], &uv[1], shader.material.base_transform)
		packed_alpha := texture.sample_trilinear_quad4(
			shader.texture,
			uv[0],
			uv[1],
			transform_derivatives(textures.derivatives[set], shader.material.base_transform),
			&textures.footprints,
		)
		for lane in 0 ..< 4 {
			sampled_alpha[lane] = f32((packed_alpha[lane] >> 24) & 0xFF) / 255
		}
	}

	sampled_coat := sample_slot_quad(
		&textures,
		shader.clearcoat_texture,
		shader.material.clearcoat_texcoord,
		&shader.material.clearcoat_transform,
		{{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}},
	)
	sampled_coat_rough := sample_slot_quad(
		&textures,
		shader.clearcoat_roughness_texture,
		shader.material.coat_rough_texcoord,
		&shader.material.coat_rough_transform,
		{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}},
	)
	sampled_specular := sample_slot_quad(
		&textures,
		shader.specular_texture,
		shader.material.specular_texcoord,
		&shader.material.specular_transform,
		{{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}},
	)
	sampled_spec_color := sample_slot_quad(
		&textures,
		shader.specular_color_texture,
		shader.material.specular_color_texcoord,
		&shader.material.specular_color_transform,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_sheen_color := sample_slot_quad(
		&textures,
		shader.sheen_color_texture,
		shader.material.sheen_color_texcoord,
		&shader.material.sheen_color_transform,
		{{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}},
	)
	sampled_irid := sample_slot_quad(
		&textures,
		shader.iridescence_texture,
		shader.material.iridescence_texcoord,
		&shader.material.iridescence_transform,
		{{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}},
	)
	sampled_transmission := sample_slot_quad(
		&textures,
		shader.transmission_factor_texture,
		shader.material.transmission_texcoord,
		&shader.material.transmission_transform,
		{{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}},
	)
	sampled_irid_thick := sample_slot_quad(
		&textures,
		shader.iridescence_thickness_texture,
		shader.material.iridescence_thickness_texcoord,
		&shader.material.iridescence_thickness_transform,
		{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}},
	)
	sampled_thickness := sample_slot_quad(
		&textures,
		shader.thickness_texture,
		shader.material.thickness_texcoord,
		&shader.material.thickness_transform,
		{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}},
	)
	sampled_aniso := sample_slot_quad(
		&textures,
		shader.anisotropy_texture,
		shader.material.anisotropy_texcoord,
		&shader.material.anisotropy_transform,
		{{0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}},
	)

	// glTF sheenRoughnessTexture reads the A channel of the packed texel.
	sampled_sheen_rough_a := [4]f32{1, 1, 1, 1}
	{
		packed := sample_slot_packed(
			&textures,
			shader.sheen_roughness_texture,
			shader.material.sheen_roughness_texcoord,
			&shader.material.sheen_roughness_transform,
			{0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF},
		)
		for lane in 0 ..< 4 {
			sampled_sheen_rough_a[lane] = f32(packed[lane] >> 24) / 255
		}
	}

	surf_normals := quad_perturb_normals(&pixels, sampled_normal, use_normal_map)
	resolve_ctx := Pbr_Resolve_Ctx {
		shader                = shader,
		base                  = base,
		visible               = quad.visible,
		samples               = &pixels,
		surf_normals          = surf_normals,
		sampled_base          = sampled_base,
		sampled_mr            = sampled_mr,
		sampled_emissive      = sampled_emissive,
		sampled_alpha         = sampled_alpha,
		sampled_coat          = sampled_coat,
		sampled_coat_rough    = sampled_coat_rough,
		sampled_specular      = sampled_specular,
		sampled_spec_color    = sampled_spec_color,
		sampled_sheen_color   = sampled_sheen_color,
		sampled_sheen_rough_a = sampled_sheen_rough_a,
		sampled_irid          = sampled_irid,
		sampled_transmission  = sampled_transmission,
		sampled_irid_thick    = sampled_irid_thick,
		sampled_thickness     = sampled_thickness,
		sampled_aniso         = sampled_aniso,
	}

	surfaces, sun_visibility := resolve_quad_materials(&resolve_ctx)
	shade_and_store_quad(
		{
			color = color,
			hdr = hdr,
			width = width,
			x = quad.x,
			y = quad.y,
			depth = quad.depth,
			z = quad.z,
		},
		&resolve_ctx,
		surfaces,
		sun_visibility,
		sampled_occlusion,
	)
}
