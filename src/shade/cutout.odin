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
	F32x4 :: simd.f32x4
	offset := ATTR_UV1 if ctx.cutout.texcoord == 1 else ATTR_UV
	uv: [2]F32x4
	for vertex, k in ctx.vertices {
		uv.x += quad.a[k] * F32x4(vertex.attrs[offset])
		uv.y += quad.a[k] * F32x4(vertex.attrs[offset + 1])
	}

	u, v := simd.to_array(uv.x), simd.to_array(uv.y)
	apply_uv_transform(&u, &v, ctx.cutout.transform)
	derivatives := transform_derivatives(texture.quad_derivatives(uv), ctx.cutout.transform)
	texels := texture.sample_trilinear_quad4(ctx.cutout.texture, u, v, derivatives)
	z := ctx.z_ndc
	depth := simd.to_array(
		quad.l[0] * F32x4(z[0]) + quad.l[1] * F32x4(z[1]) + quad.l[2] * F32x4(z[2]),
	)
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 ||
		   f32(texels[lane] >> 24) / 255 * ctx.cutout.alpha < ctx.cutout.cutoff {
			continue
		}
		ctx.depth[(quad_y + (lane >> 1)) * ctx.size + quad_x + (lane & 1)] = depth[lane]
	}
}
