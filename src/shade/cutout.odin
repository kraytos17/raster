package shade

// Depth-only rasterization of surfaces whose base-colour alpha cuts holes in
// them, for shadow maps.

import "core:simd"
import "src:pbr"
import "src:raster"
import "src:texture"

// Which texels of a surface are solid: those with texel alpha times `alpha`
// at least `cutoff`. The zero value is an opaque surface.
Cutout :: struct {
	texture:   ^texture.Texture,
	texcoord:  int,
	transform: pbr.Uv_Transform,
	alpha:     f32,
	cutoff:    f32,
}

// The cutout of one material's base-colour texture at the given cutoff.
cutout_of :: proc(material: ^pbr.Material, tex: ^texture.Texture, cutoff: f32) -> Cutout {
	return {
		texture   = tex,
		texcoord  = material.texcoords[.Base_Color],
		transform = material.transforms[.Base_Color],
		alpha     = material.alpha,
		cutoff    = cutoff,
	}
}

@(private = "file")
Cutout_Context :: struct {
	depth:    []f32,
	size:     int,
	vertices: ^[3]raster.Clip_Vertex,
	z_ndc:    [3]f32,
	cutout:   ^Cutout,
}

// Writes the depth of the solid pixels of `tri` that are nearer than `depth`,
// restricted to `region`. The vertices carry their uvs as vertex() lays them
// out, and `cutout.texture` must be set.
rasterize_cutout :: proc(
	depth: []f32,
	size: int,
	tri: ^Prepared_Triangle,
	cutout: ^Cutout,
	region: raster.Raster_Region,
) {
	ctx := Cutout_Context {
		depth    = depth,
		size     = size,
		vertices = &tri.vertices,
		z_ndc    = tri.setup.z_ndc,
		cutout   = cutout,
	}
	raster.rasterize_triangle_quads(
		Cutout_Context,
		tri.setup,
		size,
		size,
		depth,
		&ctx,
		cutout_quad,
		region,
		nil,
		false,
	)
}

@(private = "file")
cutout_quad :: proc(ctx: ^Cutout_Context, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	solid := cutout_solid(ctx.cutout, ctx.vertices, quad)
	store_quad_depth(ctx.depth, ctx.size, quad_x, quad_y, solid, quad, &ctx.z_ndc)
}

// The visible pixels of a quad that the alpha of its surface leaves solid.
cutout_solid :: proc(
	cutout: ^Cutout,
	vertices: ^[3]raster.Clip_Vertex,
	quad: ^raster.Quad_Barycentrics,
) -> (
	solid: u32,
) {
	texels: [4]u32 = max(u32)
	if cutout.texture != nil {
		offset := ATTR_UV1 if cutout.texcoord == 1 else ATTR_UV
		uv: [2]simd.f32x4
		for vertex, k in vertices {
			uv.x += quad.a[k] * simd.f32x4(vertex.attrs[offset])
			uv.y += quad.a[k] * simd.f32x4(vertex.attrs[offset + 1])
		}

		u, v := simd.to_array(uv.x), simd.to_array(uv.y)
		apply_uv_transform(&u, &v, cutout.transform)
		derivatives := transform_derivatives(texture.quad_derivatives(uv), cutout.transform)
		texels = texture.sample_trilinear_quad4(cutout.texture, u, v, derivatives)
	}
	for lane in 0 ..< 4 {
		bit := u32(1) << uint(lane)
		if quad.visible_mask & bit != 0 &&
		   !(f32(texels[lane] >> 24) / 255 * cutout.alpha < cutout.cutoff) {
			solid |= bit
		}
	}
	return solid
}

// Writes the depth of the `pixels` of a quad, by the rasterizer's own expression, so
// that every pass agrees on it bit for bit.
store_quad_depth :: proc(
	depth: []f32,
	width, x, y: int,
	pixels: u32,
	quad: ^raster.Quad_Barycentrics,
	z: ^[3]f32,
) {
	values := simd.to_array(
		quad.l[0] * simd.f32x4(z[0]) + quad.l[1] * simd.f32x4(z[1]) + quad.l[2] * simd.f32x4(z[2]),
	)
	for value, lane in values {
		if pixels & (1 << uint(lane)) != 0 {
			depth[(y + (lane >> 1)) * width + x + (lane & 1)] = value
		}
	}
}
