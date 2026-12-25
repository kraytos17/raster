package floor

import "core:math"
import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:raster"
import "src:vmath"

// One pixel of Quad_Samples, for shading a pixel at a time.
Pbr_Sample :: struct {
	uv:       vmath.Vec2,
	normal:   vmath.Vec3,
	position: vmath.Vec3,
	light:    vmath.Vec4,
	tangent:  vmath.Vec4,
	color:    vmath.Vec4,
	uv1:      vmath.Vec2,
}

@(private)
unload_samples :: proc(samples: ^Quad_Samples) -> [4]Pbr_Sample {
	lanes := (^[QUAD_SAMPLE_COUNT][4]f32)(samples)
	pixels: [4][QUAD_SAMPLE_COUNT]f32
	for lane in 0 ..< 4 {
		for i in 0 ..< QUAD_SAMPLE_COUNT {
			pixels[lane][i] = lanes[i][lane]
		}
	}
	return transmute([4]Pbr_Sample)pixels
}

// Single-sample shadow test with an inner normalize, matching
// FloorShader::shadow_lit. Used by the PBR quad path; the diffuse path
// shares one normalize via shadow_lit_dot instead.
shadow_lit :: proc(shader: ^Shader, light_clip: vmath.Vec4, normal: vmath.Vec3) -> bool {
	if shader.shadow_map == nil || light_clip.w <= 0 {
		return true
	}

	inv_w := 1 / light_clip.w
	ndc_x := light_clip.x * inv_w
	ndc_y := light_clip.y * inv_w
	ndc_z := light_clip.z * inv_w
	if !is_finite_f32(ndc_x) || !is_finite_f32(ndc_y) || !is_finite_f32(ndc_z) {
		return true
	}
	if ndc_x < -1 || ndc_x > 1 || ndc_y < -1 || ndc_y > 1 || ndc_z < 0 || ndc_z > 1 {
		return true
	}

	sample := raster.viewport_to_screen(ndc_x, ndc_y, SHADOW_MAP_SIZE, SHADOW_MAP_SIZE)
	size := f32(SHADOW_MAP_SIZE)
	if sample.x < 0 || sample.y < 0 || sample.x >= size || sample.y >= size {
		return true
	}

	ix := int(sample.x)
	iy := int(sample.y)
	texel := shader.shadow_map.depth[iy * SHADOW_MAP_SIZE + ix]
	dot := vmath.dot(vmath.normalize(normal), shader.sun_direction)
	slope := 1 - max(dot, 0)
	bias := shader.shadow_bias + shader.shadow_slope * slope
	return ndc_z + bias >= texel
}

// Sun visibility of one PBR pixel: 0 or 1 from the single-sample test, or the
// filtered fraction when a soft shadow is bound.
shadow_visibility :: proc(
	shader: ^Shader,
	sample: ^Pbr_Sample,
	shading_normal: vmath.Vec3,
) -> f32 {
	if shader.soft_shadow != nil {
		return soft_shadow_visibility(
			shader.soft_shadow,
			sample.light,
			vmath.normalize(sample.normal),
			shader.sun_direction,
		)
	}
	return 1 if shadow_lit(shader, sample.light, shading_normal) else 0
}

// Ambient plus one sun-lit Cook-Torrance lobe with split-sum IBL. The
// irradiance fill replaces the flat ambient when an environment is bound;
// with none bound the caller passes a uniform-ambient irradiance and zero
// specular/coat, which keeps the legacy computation bit-identical.
punctual_attenuation :: proc(distance, range: f32) -> f32 {
	if distance <= 0 {
		return 0
	}

	inv_d2 := 1 / (distance * distance)
	if range <= 0 {
		return inv_d2
	}

	x := distance / range
	cutoff := clamp(1 - x * x * x * x, 0, 1)
	return cutoff * cutoff * inv_d2
}

spot_cone_falloff :: proc(cos_view, inner_cosine, outer_cosine: f32) -> f32 {
	if inner_cosine == outer_cosine {
		return cos_view >= inner_cosine ? 1 : 0
	}

	t := clamp((cos_view - outer_cosine) / (inner_cosine - outer_cosine), 0, 1)
	return t * t * (3 - 2 * t)
}

shade_pbr :: proc(
	shader: ^Shader,
	resolved: pbr.Material,
	position, normal: vmath.Vec3,
	tangent: vmath.Vec4,
	visibility: f32,
	irradiance, env_specular: vmath.Vec3,
	dfg: vmath.Vec2,
	coat_light: vmath.Vec3,
	ambient_occlusion: f32,
) -> vmath.Vec3 {
	if resolved.unlit {
		return resolved.base_color
	}

	n := vmath.normalize(normal)
	view := vmath.normalize(shader.eye_position - position)
	sun_radiance := shader.sun_radiance
	direct := pbr.evaluate_direct(
		resolved,
		n,
		view,
		shader.sun_direction,
		sun_radiance,
		visibility,
		tangent,
	)
	for li in 0 ..< shader.punctual_count {
		pl := shader.punctual[li]
		switch pl.kind {
		case .Directional:
			direct += pbr.evaluate_direct(
				resolved,
				n,
				view,
				-pl.direction,
				pl.radiance,
				1,
				tangent,
			)
		case .Point:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				att := punctual_attenuation(dist, pl.range)
				direct += pbr.evaluate_direct(
					resolved,
					n,
					view,
					to_light / dist,
					pl.radiance * att,
					1,
					tangent,
				)
			}
		case .Spot:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				l_dir := to_light / dist
				cone := spot_cone_falloff(
					vmath.dot(-l_dir, pl.direction),
					pl.inner_cosine,
					pl.outer_cosine,
				)
				if cone > 0 {
					att := punctual_attenuation(dist, pl.range) * cone
					direct += pbr.evaluate_direct(
						resolved,
						n,
						view,
						l_dir,
						pl.radiance * att,
						1,
						tangent,
					)
				}
			}
		}
	}

	dielectric := 1 - vmath.saturate(resolved.metallic)
	diffuse := vmath.Vec3 {
		resolved.base_color.x * (irradiance.x * dielectric) * ambient_occlusion,
		resolved.base_color.y * (irradiance.y * dielectric) * ambient_occlusion,
		resolved.base_color.z * (irradiance.z * dielectric) * ambient_occlusion,
	}

	sheen_scaling := f32(1)
	sheen_color := resolved.sheen_color_factor
	sheen_max := max(sheen_color.x, max(sheen_color.y, sheen_color.z))
	if sheen_max > 0 {
		sheen_e := pbr.sheen_energy(
			vmath.saturate(vmath.dot(n, view)),
			resolved.sheen_roughness_factor,
		)

		sheen_scaling = clamp(1 - sheen_max * sheen_e, 0, 1)
		diffuse = {
			(resolved.base_color.x * dielectric * sheen_scaling + sheen_color.x * sheen_e) *
			irradiance.x *
			ambient_occlusion,
			(resolved.base_color.y * dielectric * sheen_scaling + sheen_color.y * sheen_e) *
			irradiance.y *
			ambient_occlusion,
			(resolved.base_color.z * dielectric * sheen_scaling + sheen_color.z * sheen_e) *
			irradiance.z *
			ambient_occlusion,
		}
	}

	parameters := pbr.make_metallic_roughness(
		resolved.base_color,
		resolved.metallic,
		resolved.perceptual_roughness,
		0,
		pbr.specular_tint(resolved),
		pbr.dielectric_f0(resolved),
	)
	specular := pbr.apply_split_sum_specular(
		env_specular,
		parameters.f0,
		dfg,
		resolved.env_specular_scale * sheen_scaling,
	)

	specular.x *= ambient_occlusion
	specular.y *= ambient_occlusion
	specular.z *= ambient_occlusion
	transmission_amount := vmath.saturate(resolved.transmission)
	transmitted_contrib: vmath.Vec3 = {}
	if transmission_amount > 0 && shader.transmission_texture != nil {
		ior := resolved.ior
		if ior < 1 {
			ior = 1.5
		}

		eta := 1 / ior
		cos_theta := vmath.saturate(vmath.dot(n, view))
		k := 1 - eta * eta * (1 - cos_theta * cos_theta)
		incident := -view
		refr := incident - n * (2 * vmath.dot(n, incident))
		if k >= 0 {
			refr = eta * incident + n * (eta * cos_theta - math.sqrt(k))
		}

		view_dist := vmath.length(shader.eye_position - position)
		probe_dist := view_dist * 0.02
		if probe_dist > 0 {
			probe := position + refr * probe_dist
			clip := vmath.mul_mat_vec(shader.model_view_projection, {probe.x, probe.y, probe.z, 1})
			if clip.w > 0 {
				suv := vmath.Vec2{clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5}
				tt := shader.transmission_texture
				rough := vmath.saturate(resolved.perceptual_roughness)
				lod_t := rough * rough * f32(len(tt.levels) - 1)
				sampled := texture.sample_trilinear_linear(tt, suv.x, suv.y, lod_t)
				att := vmath.Vec3{1, 1, 1}
				if resolved.attenuation_distance > 0 {
					att_c := resolved.attenuation_color
					if att_c.x == 0 && att_c.y == 0 && att_c.z == 0 {
						att_c = {1, 1, 1}
					}

					ratio := probe_dist / resolved.attenuation_distance
					att = {
						math.pow(clamp(att_c.x, 0, 1), ratio),
						math.pow(clamp(att_c.y, 0, 1), ratio),
						math.pow(clamp(att_c.z, 0, 1), ratio),
					}
				}
				transmitted_contrib = {
					sampled.x * att.x * resolved.base_color.x * transmission_amount,
					sampled.y * att.y * resolved.base_color.y * transmission_amount,
					sampled.z * att.z * resolved.base_color.z * transmission_amount,
				}
				diffuse *= (1 - transmission_amount)
			}
		}
	}
	return vmath.Vec3 {
		direct.x +
		diffuse.x +
		specular.x +
		coat_light.x +
		resolved.emissive.x +
		transmitted_contrib.x,
		direct.y +
		diffuse.y +
		specular.y +
		coat_light.y +
		resolved.emissive.y +
		transmitted_contrib.y,
		direct.z +
		diffuse.z +
		specular.z +
		coat_light.z +
		resolved.emissive.z +
		transmitted_contrib.z,
	}
}

// Quads of one draw, collected so that two are shaded together. They are stored
// in any order, so no pixel may be visible in more than one of them.
Pbr_Batch :: struct {
	fb:      ^memory.Framebuffer,
	shader:  ^Shader,
	base:    pbr.Material,
	quads:   [2]Pbr_Quad,
	count:   int,
	samples: [2]Quad_Samples,
}

// Leaves the quads and samples unset, so a triangle costs no clearing.
pbr_batch_init :: proc(batch: ^Pbr_Batch, fb: ^memory.Framebuffer, shader: ^Shader) {
	batch.fb, batch.shader = fb, shader
	batch.base = pbr_draw_material(shader)
	batch.count = 0
}

// Room for the samples of the next quad, unused by a quad that still waits.
pbr_batch_samples :: proc(batch: ^Pbr_Batch) -> ^Quad_Samples {
	taken := batch.count == 1 && batch.quads[0].samples == &batch.samples[0]
	return &batch.samples[1 if taken else 0]
}

// Adds a quad whose samples are in the room last given out. One such room can
// serve several quads.
pbr_batch_add :: proc(batch: ^Pbr_Batch, quad: Pbr_Quad) {
	batch.quads[batch.count] = quad
	batch.count += 1
	if batch.count == len(batch.quads) {
		pbr_batch_flush(batch)
	}
}

// Shades what still waits. Call it after the last quad.
pbr_batch_flush :: proc(batch: ^Pbr_Batch) {
	if batch.count == 0 {
		return
	}
	fb := batch.fb
	quads := batch.quads[:batch.count]
	store_pbr_quads(fb.color, fb.hdr, fb.width, batch.shader, &batch.base, quads)
	batch.count = 0
}

// Rasterizer user context for one PBR triangle's quads.
@(private = "file")
Pbr_Draw_Context :: struct {
	batch:    Pbr_Batch,
	vertices: ^[3]raster.Clip_Vertex,
}

@(private = "file")
draw_pbr_quad_emit :: proc(
	ctx: ^Pbr_Draw_Context,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	samples := pbr_batch_samples(&ctx.batch)
	interpolate_quad(samples, ctx.vertices, quad.a)
	derivatives := texture.quad_derivatives(samples.uv)
	pbr_batch_add(&ctx.batch, {samples, derivatives, quad.visible_mask, quad_x, quad_y})
}

// Rasterizes one prepared triangle with the PBR shader into the color and
// depth planes of `fb`, restricted to `region`.
rasterize_prepared_pbr :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	ctx: Pbr_Draw_Context = ---
	pbr_batch_init(&ctx.batch, fb, shader)
	ctx.vertices = &tri.vertices
	raster.rasterize_triangle_quads(
		Pbr_Draw_Context,
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		draw_pbr_quad_emit,
		region,
		hiz,
	)
	pbr_batch_flush(&ctx.batch)
}

// Rasterizes one clipped triangle with the PBR shader into the color and
// depth planes of `fb`.
draw_pbr_triangle :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	a, b, c: raster.Clip_Vertex,
	stats: ^Stats_Local = nil,
) {
	inverse_w: [3]f32
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	verts := [3]raster.Clip_Vertex{a, b, c}
	for corner in 0 ..< 3 {
		clip := verts[corner].pos
		inverse_w[corner] = 1 / clip.w
		reverse_z[corner] = clip.z * inverse_w[corner]
		screen[corner] = raster.viewport_to_screen(
			clip.x * inverse_w[corner],
			clip.y * inverse_w[corner],
			fb.width,
			fb.height,
		)
	}

	fixup_backfacing(&verts, &screen, &inverse_w, &reverse_z, shader.material.double_sided)
	setup, err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if err != .None {
		return
	}

	tri := Prepared_Triangle {
		setup    = setup,
		vertices = verts,
	}
	if stats != nil {
		stats.prepared_triangles += 1
	}

	rasterize_prepared_pbr(fb, shader, &tri, raster.FULL_REGION)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh through the PBR path. With chunks, only
// chunks surviving the frustum test are drawn, in order; without chunks
// the loop below is the exact legacy path. Returns false on a clip error.
draw_pbr_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
	diagnostics: ^Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
) -> bool {
	local: Stats_Local
	triangle_count := len(mesh.indices) / 3
	if len(chunks) == 0 {
		for triangle_index in 0 ..< triangle_count {
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}

		diagnostics_merge(&local, diagnostics)
		return true
	}
	for chunk in chunks {
		local.source_chunks += 1
		if assets.chunk_outside_clip_frustum(shader.model_view_projection, chunk, 1.0) {
			local.frustum_rejected_chunks += 1
			continue
		}

		_ = assets.chunk_distance_to(chunk, lod)
		for triangle_index in chunk.first_triangle ..< min(chunk.first_triangle + chunk.triangle_count, triangle_count) {
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

@(private = "file")
draw_pbr_triangle_indexed :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
	triangle_index: int,
	stats: ^Stats_Local,
) -> bool {
	fan: raster.Clip_Fan = ---
	ok := clip_source_triangle(Shader, vertex, shader, mesh, triangle_index, 1, &fan, stats)
	if !ok {
		return false
	}
	for clipped in 0 ..< fan.count {
		tri := fan.triangles[clipped]
		draw_pbr_triangle(fb, shader, tri[0], tri[1], tri[2], stats)
	}
	return true
}
