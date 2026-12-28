package shade

import "core:math"
import "core:simd"
import "src:pbr"
import "src:vmath"
import "src:wide"

@(private)
quad_perturb_normals :: proc(
	samples: ^[4]Pbr_Sample,
	sampled_normal: [4]vmath.Vec3,
	use_normal_map: bool,
) -> [4]vmath.Vec3 {
	surf_normals: [4]vmath.Vec3
	if use_normal_map {
		// Transpose to SoA, perturb all four lanes identically, transpose
		// back. Invisible lanes compute defined values that are never read.
		pnx, pny, pnz, ptx, pty, ptz, ptw, pmx, pmy, pmz: [4]f32
		for lane in 0 ..< 4 {
			normal := samples[lane].normal
			tangent := samples[lane].tangent
			decoded := sampled_normal[lane]
			pnx[lane], pny[lane], pnz[lane] = normal.x, normal.y, normal.z
			ptx[lane], pty[lane], ptz[lane], ptw[lane] = tangent.x, tangent.y, tangent.z, tangent.w
			pmx[lane] = decoded.x * 2 - 1
			pmy[lane] = decoded.y * 2 - 1
			pmz[lane] = decoded.z * 2 - 1
		}

		pox, poy, poz := wide.perturb_normals(
			simd.from_array(pnx),
			simd.from_array(pny),
			simd.from_array(pnz),
			simd.from_array(ptx),
			simd.from_array(pty),
			simd.from_array(ptz),
			simd.from_array(ptw),
			simd.from_array(pmx),
			simd.from_array(pmy),
			simd.from_array(pmz),
		)

		ox := simd.to_array(pox)
		oy := simd.to_array(poy)
		oz := simd.to_array(poz)
		for lane in 0 ..< 4 {
			surf_normals[lane] = {ox[lane], oy[lane], oz[lane]}
		}
	} else {
		for lane in 0 ..< 4 {
			surf_normals[lane] = samples[lane].normal
		}
	}
	return surf_normals
}

@(private)
Pbr_Resolve_Ctx :: struct {
	shader:                ^Shader,
	base:                  ^pbr.Material,
	visible:               u32,
	samples:               ^[4]Pbr_Sample,
	surf_normals:          [4]vmath.Vec3,
	sampled_base:          [4]vmath.Vec3,
	sampled_mr:            [4]vmath.Vec3,
	sampled_emissive:      [4]vmath.Vec3,
	sampled_alpha:         [4]f32,
	sampled_coat:          [4]vmath.Vec3,
	sampled_coat_rough:    [4]vmath.Vec3,
	sampled_specular:      [4]vmath.Vec3,
	sampled_spec_color:    [4]vmath.Vec3,
	sampled_retro:         [4]vmath.Vec3,
	sampled_sheen_color:   [4]vmath.Vec3,
	sampled_sheen_rough_a: [4]f32,
	sampled_irid:          [4]vmath.Vec3,
	sampled_transmission:  [4]vmath.Vec3,
	sampled_irid_thick:    [4]vmath.Vec3,
	sampled_thickness:     [4]vmath.Vec3,
	sampled_aniso:         [4]vmath.Vec3,
}

// The draw-constant part of every pixel's material: saturated factors and
// resolved UV transforms, with no texture applied.
pbr_draw_material :: proc(shader: ^Shader) -> pbr.Material {
	return pbr.resolve_textured_material(shader.material, {1, 1, 1}, {}, false)
}

// The material fields that can differ between pixels of one draw.
Surface :: struct {
	base_color, emissive, specular_color, sheen_color:          vmath.Vec3,
	metallic, roughness, alpha, clearcoat, clearcoat_roughness: f32,
	specular_factor, sheen_roughness, iridescence:              f32,
	transmission, iridescence_thickness, anisotropy, thickness: f32,
	retroreflection:                                            f32,
	anisotropy_direction:                                       vmath.Vec2,
}

// Writes one pixel's fields over the draw material.
apply_surface :: proc(material: ^pbr.Material, surface: ^Surface) {
	material.base_color = surface.base_color
	material.metallic = surface.metallic
	material.perceptual_roughness = surface.roughness
	material.emissive = surface.emissive
	material.specular_color_factor = surface.specular_color
	material.retroreflection = surface.retroreflection
	material.sheen_color_factor = surface.sheen_color
	material.alpha = surface.alpha
	material.clearcoat = surface.clearcoat
	material.clearcoat_roughness = surface.clearcoat_roughness
	material.specular_factor = surface.specular_factor
	material.sheen_roughness_factor = surface.sheen_roughness
	material.iridescence = surface.iridescence
	material.transmission = surface.transmission
	material.thickness = surface.thickness
	material.iridescence_thickness = surface.iridescence_thickness
	material.anisotropy = surface.anisotropy
	material.anisotropy_direction = surface.anisotropy_direction
}

@(private)
resolve_quad_materials :: proc(
	ctx: ^Pbr_Resolve_Ctx,
) -> (
	surfaces: [4]Surface,
	sun_visibility: [4]f32,
) {
	shader := ctx.shader
	aniso_cos := math.cos(shader.material.anisotropy_rotation)
	aniso_sin := math.sin(shader.material.anisotropy_rotation)
	for lane in 0 ..< 4 {
		if ctx.visible & (1 << uint(lane)) == 0 {
			continue
		}

		base := ctx.base
		base_color, metallic, roughness := pbr.textured_surface(
			shader.material,
			ctx.sampled_base[lane],
			ctx.sampled_mr[lane],
			shader.metallic_roughness_texture != nil,
		)

		color := ctx.samples[lane].color
		surface := &surfaces[lane]
		surface^ = {
			base_color            = base_color * vmath.Vec3{color.x, color.y, color.z},
			metallic              = metallic,
			roughness             = roughness,
			emissive              = base.emissive * ctx.sampled_emissive[lane],
			alpha                 = base.alpha * ctx.sampled_alpha[lane],
			clearcoat             = vmath.saturate(base.clearcoat * ctx.sampled_coat[lane].z),
			clearcoat_roughness   = vmath.saturate(
				base.clearcoat_roughness * ctx.sampled_coat_rough[lane].y,
			),
			specular_factor       = vmath.saturate(
				base.specular_factor * ctx.sampled_specular[lane].z,
			),
			specular_color        = base.specular_color_factor * ctx.sampled_spec_color[lane],
			retroreflection       = vmath.saturate(
				base.retroreflection * ctx.sampled_retro[lane].x,
			),
			sheen_color           = base.sheen_color_factor * ctx.sampled_sheen_color[lane],
			sheen_roughness       = vmath.saturate(
				base.sheen_roughness_factor * ctx.sampled_sheen_rough_a[lane],
			),
			iridescence           = base.iridescence,
			transmission          = base.transmission,
			thickness             = base.thickness,
			iridescence_thickness = base.iridescence_thickness,
			anisotropy            = base.anisotropy,
			anisotropy_direction  = base.anisotropy_direction,
		}
		if shader.iridescence_texture != nil {
			surface.iridescence = vmath.saturate(surface.iridescence * ctx.sampled_irid[lane].x)
		}
		if shader.transmission_factor_texture != nil {
			surface.transmission = vmath.saturate(
				surface.transmission * ctx.sampled_transmission[lane].x,
			)
		}
		if shader.thickness_texture != nil {
			surface.thickness = base.thickness * ctx.sampled_thickness[lane].y
		}
		if shader.iridescence_thickness_texture != nil {
			surface.iridescence_thickness = vmath.lerp(
				base.iridescence_thickness_minimum,
				base.iridescence_thickness_maximum,
				ctx.sampled_irid_thick[lane].y,
			)
		}
		if shader.anisotropy_texture != nil {
			surface.anisotropy = vmath.saturate(surface.anisotropy * ctx.sampled_aniso[lane].z)
			aniso_dir2 := vmath.Vec2 {
				ctx.sampled_aniso[lane].x * 2 - 1,
				ctx.sampled_aniso[lane].y * 2 - 1,
			}

			aniso_len2 := aniso_dir2.x * aniso_dir2.x + aniso_dir2.y * aniso_dir2.y
			if aniso_len2 > 0 {
				aniso_inv_len := 1 / math.sqrt(aniso_len2)
				aniso_dir2 = {aniso_dir2.x * aniso_inv_len, aniso_dir2.y * aniso_inv_len}
				surface.anisotropy_direction = {
					aniso_cos * aniso_dir2.x - aniso_sin * aniso_dir2.y,
					aniso_sin * aniso_dir2.x + aniso_cos * aniso_dir2.y,
				}
			}
		}
		sun_visibility[lane] = shadow_visibility(
			shader,
			&ctx.samples[lane],
			ctx.surf_normals[lane],
		)
	}
	return surfaces, sun_visibility
}
