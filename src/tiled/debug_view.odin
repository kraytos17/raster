package tiled

// Draws one property of the visible surfaces instead of shading them. It shares
// the renderer's preparation, binning and visibility buffer, so what it shows is
// what the shaded frame is made of.

import "core:math"
import "core:simd"
import "src:camera"
import clr "src:color"
import "src:executor"
import "src:framebuffer"
import "src:pbr"
import "src:raster"
import "src:shade"
import "src:texture"
import "src:vmath"

Debug_View :: enum {
	None,
	Albedo,
	Normals,
	Roughness_Metal, // green = roughness, blue = metalness, as glTF packs them
	Wireframe,
	Depth,
}

@(private = "file")
Debug_Ctx :: struct {
	fb:          ^framebuffer.Framebuffer,
	state:       ^State,
	view:        Debug_View,
	forward:     vmath.Vec3,
	near, range: f32, // view depth span the Depth view spreads over
}

// Draws `view` of `draws` into fb.color, already display encoded. Pixels no
// surface covers keep what fb held, so clear or fill it first; fb.depth must be
// cleared to zero.
draw_debug :: proc(
	fb: ^framebuffer.Framebuffer,
	draws: []Draw,
	cam: camera.Camera,
	state: ^State,
	view: Debug_View,
) -> bool {
	prepare_draws(fb, draws, cam, state, false, .Pbr, nil) or_return
	// The span of the meshes along the view direction.
	direction, _ := camera.direction(cam)
	near, far := max(f32), min(f32)
	for draw in draws {
		for position in draw.mesh.positions {
			depth := vmath.dot(position - cam.position, direction)
			near, far = min(near, depth), max(far, depth)
		}
	}

	ctx := Debug_Ctx {
		fb      = fb,
		state   = state,
		view    = view,
		forward = direction,
		near    = near,
		range   = max(far - near, 1e-6),
	}
	executor.execute(
		Debug_Ctx,
		&state.executor,
		tile_bin_count(&state.bins),
		&ctx,
		debug_tile_worker,
	)
	return true
}

@(private = "file")
debug_tile_worker :: proc(ctx: ^Debug_Ctx, tile: int) {
	bins := &ctx.state.bins
	bin := tile_bin_indices(bins, tile)
	if len(bin) == 0 {
		return
	}

	region := tile_region(bins.columns, tile, ctx.fb.width, ctx.fb.height)
	prepared := ctx.state.thread_pending
	buffer := &deferred_buffer
	source := triangle_source(ctx.state)
	for packed in bin {
		tri := binned_triangle(prepared, packed)
		if deferred_buffer_full(buffer, tri.draw) {
			shade_debug_tile(ctx, &source, region, buffer)
		}
		rasterize_prepared_deferred(ctx.fb, &source, tri, region, nil, buffer)
	}
	shade_debug_tile(ctx, &source, region, buffer)
}

@(private = "file")
shade_debug_tile :: proc(
	ctx: ^Debug_Ctx,
	source: ^Triangle_Source,
	region: raster.Raster_Region,
	buffer: ^Deferred_Buffer,
) {
	fetch_visible(source, buffer)
	for won, index in buffer.won {
		if won == {} {
			continue
		}

		quad_x := region.min_x + index % TILE_QUADS * 2
		quad_y := region.min_y + index / TILE_QUADS * 2
		entry := &buffer.quads[index]
		for pixels, slot in won {
			if pixels == 0 {
				continue
			}

			shader := &ctx.state.draw_shaders[buffer.draws[buffer.owners[index][slot]]]
			samples: shade.Quad_Samples
			shade.interpolate_quad(&samples, entry.vertices[slot], entry.weights[slot])
			colors := debug_quad(ctx, shader, &samples, &entry.weights[slot])
			for lane in 0 ..< 4 {
				if pixels & (1 << uint(lane)) != 0 {
					x, y := quad_x + lane % 2, quad_y + lane / 2
					ctx.fb.color[y * ctx.fb.width + x] = colors[lane]
				}
			}
		}
	}
	deferred_buffer_reset(buffer)
}

// Samples `tex` for a quad with the slot's UV transform, as bytes 0..1.
@(private = "file")
sample_quad :: proc(
	tex: ^texture.Texture,
	samples: ^shade.Quad_Samples,
	texcoord: int,
	transform: pbr.Uv_Transform,
) -> (
	channels: [4]vmath.Vec4,
) {
	uvs := samples.uv1 if texcoord == 1 else samples.uv
	derivatives := texture.quad_derivatives(uvs)
	u, v := simd.to_array(uvs.x), simd.to_array(uvs.y)
	shade.apply_uv_transform(&u, &v, transform)
	packed := texture.sample_trilinear_quad4(
		tex,
		u,
		v,
		shade.transform_derivatives(derivatives, transform),
	)
	for texel, lane in packed {
		channels[lane] = {
			f32((texel >> 16) & 0xFF) / 255,
			f32((texel >> 8) & 0xFF) / 255,
			f32(texel & 0xFF) / 255,
			f32(texel >> 24) / 255,
		}
	}
	return channels
}

@(private = "file")
pack_bytes :: proc(color: vmath.Vec3) -> u32 {
	r := u32(clamp(color.x, 0, 1) * 255 + 0.5)
	g := u32(clamp(color.y, 0, 1) * 255 + 0.5)
	b := u32(clamp(color.z, 0, 1) * 255 + 0.5)
	return 0xFF000000 | r << 16 | g << 8 | b
}

@(private = "file")
pack_linear :: proc(color: vmath.Vec3) -> u32 {
	return(
		0xFF000000 |
		clr.encode_byte(color.x) << 16 |
		clr.encode_byte(color.y) << 8 |
		clr.encode_byte(color.z) \
	)
}

@(private = "file")
lane_vec3 :: proc(v: [3]simd.f32x4, lane: int) -> vmath.Vec3 {
	return {simd.to_array(v.x)[lane], simd.to_array(v.y)[lane], simd.to_array(v.z)[lane]}
}

@(private = "file")
debug_quad :: proc(
	ctx: ^Debug_Ctx,
	shader: ^shade.Shader,
	samples: ^shade.Quad_Samples,
	weights: ^[3]simd.f32x4,
) -> (
	colors: [4]u32,
) {
	material := &shader.material
	switch ctx.view {
	case .None:
	case .Albedo:
		texels: [4]vmath.Vec4 = {
			0 ..< 4 = 1,
		}
		if shader.textures[.Base_Color] != nil {
			texels = sample_quad(
				shader.textures[.Base_Color],
				samples,
				material.texcoords[.Base_Color],
				material.transforms[.Base_Color],
			)
		}
		for lane in 0 ..< 4 {
			color: vmath.Vec3
			for c in 0 ..< 3 {
				linear := clr.byte_to_linear(u32(texels[lane][c] * 255 + 0.5))
				vertex := simd.to_array(samples.color[c])[lane]
				color[c] = linear * material.base_color[c] * vertex
			}
			colors[lane] = pack_linear(color)
		}
	case .Normals:
		texels: [4]vmath.Vec4
		if shader.textures[.Normal] != nil {
			texels = sample_quad(
				shader.textures[.Normal],
				samples,
				material.texcoords[.Normal],
				material.transforms[.Normal],
			)
		}
		for lane in 0 ..< 4 {
			normal := vmath.normalize(lane_vec3(samples.normal, lane))
			if shader.textures[.Normal] != nil {
				t := lane_vec3(samples.tangent.xyz, lane)
				tangent := vmath.normalize(t - normal * vmath.dot(normal, t))
				bitangent := vmath.cross(normal, tangent) * simd.to_array(samples.tangent.w)[lane]
				local := texels[lane].xyz * 2 - 1
				normal = vmath.normalize(
					tangent * local.x + bitangent * local.y + normal * local.z,
				)
			}
			colors[lane] = pack_bytes(normal * 0.5 + 0.5)
		}
	case .Roughness_Metal:
		texels: [4]vmath.Vec4 = {
			0 ..< 4 = 1,
		}
		if shader.textures[.Metallic_Roughness] != nil {
			texels = sample_quad(
				shader.textures[.Metallic_Roughness],
				samples,
				material.texcoords[.Metallic_Roughness],
				material.transforms[.Metallic_Roughness],
			)
		}
		for lane in 0 ..< 4 {
			rough := material.perceptual_roughness * texels[lane].y
			metal := material.metallic * texels[lane].z
			colors[lane] = pack_bytes({0.05, rough, metal})
		}
	case .Wireframe:
		for lane in 0 ..< 4 {
			// Distance to the nearest edge in pixels, from how fast each weight
			// changes across the quad.
			edge: f32 = max(f32)
			for weight in weights {
				w := simd.to_array(weight)
				rate := math.hypot(w[1] - w[0], w[2] - w[0])
				edge = min(edge, w[lane] / max(rate, 1e-9))
			}

			line := 1 - math.smoothstep(f32(0.3), 1.2, edge)
			normal := vmath.normalize(lane_vec3(samples.normal, lane))
			to_eye := vmath.normalize(shader.eye_position - lane_vec3(samples.position, lane))
			facing := abs(vmath.dot(normal, to_eye))
			fill := vmath.Vec3{0.07, 0.09, 0.12} + vmath.Vec3{0.10, 0.12, 0.15} * facing
			wire := vmath.Vec3{0.35, 0.95, 0.85}
			colors[lane] = pack_bytes(fill + (wire - fill) * line)
		}
	case .Depth:
		for lane in 0 ..< 4 {
			depth := vmath.dot(
				lane_vec3(samples.position, lane) - shader.eye_position,
				ctx.forward,
			)

			near := 1 - clamp((depth - ctx.near) / ctx.range, 0, 1)
			colors[lane] = pack_bytes(vmath.Vec3(0.08 + 0.9 * near))
		}
	}
	return colors
}
