package shade

import "core:simd"
import "src:framebuffer"
import "src:pbr"
import "src:raster"
import "src:texture"

@(private)
F32x8 :: #simd[8]f32

@(private)
Vec8x3 :: [3]F32x8

@(private)
join :: #force_inline proc(a, b: simd.f32x4) -> F32x8 {
	return simd.shuffle(a, b, 0, 1, 2, 3, 4, 5, 6, 7)
}

@(private)
join3 :: #force_inline proc(a, b: [3]simd.f32x4) -> Vec8x3 {
	return {join(a.x, b.x), join(a.y, b.y), join(a.z, b.z)}
}

@(private)
join4 :: #force_inline proc(a, b: [4]simd.f32x4) -> [4]F32x8 {
	return {join(a.x, b.x), join(a.y, b.y), join(a.z, b.z), join(a.w, b.w)}
}

// One 2x2 quad to shade: bit i of `visible` is set if lane i shows.
Shading_Quad :: struct {
	samples:     ^Quad_Samples,
	derivatives: [2]texture.Quad_Derivatives, // by texture coordinate set
	visible:     u32,
	x, y:        int,
}

// Quads of one draw, collected so that two are shaded together. They are stored
// in any order, so no pixel may be visible in more than one of them.
Quad_Batch :: struct {
	fb:       ^framebuffer.Framebuffer,
	shader:   ^Shader,
	shading:  Shading,
	base:     pbr.Material, // set for PBR shading only
	uses_uv1: bool, // the second set's derivatives are read
	quads:    [2]Shading_Quad,
	count:    int,
	samples:  [2]Quad_Samples,
}

// Leaves the quads and samples unset, so a triangle costs no clearing.
quad_batch_init :: proc(
	batch: ^Quad_Batch,
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	shading: Shading,
) {
	batch.fb, batch.shader, batch.shading = fb, shader, shading
	batch.uses_uv1 = pbr.uses_texcoord1(shader.material)
	if shading == .Pbr {
		batch.base = pbr_draw_material(shader)
	}
	batch.count = 0
}

// Room for the samples of the next quad, unused by a quad that still waits.
quad_batch_samples :: proc(batch: ^Quad_Batch) -> ^Quad_Samples {
	taken := batch.count == 1 && batch.quads[0].samples == &batch.samples[0]
	return &batch.samples[1 if taken else 0]
}

// Adds a quad whose samples are in the room last given out. One such room can
// serve several quads.
quad_batch_add :: proc(batch: ^Quad_Batch, quad: Shading_Quad) {
	batch.quads[batch.count] = quad
	batch.count += 1
	if batch.count == len(batch.quads) {
		quad_batch_flush(batch)
	}
}

// Shades what still waits. Call it after the last quad.
quad_batch_flush :: proc(batch: ^Quad_Batch) {
	if batch.count == 0 {
		return
	}
	
	fb := batch.fb
	quads := batch.quads[:batch.count]
	switch batch.shading {
	case .Diffuse:
		store_diffuse_quads(fb.color, fb.hdr, fb.width, batch.shader, quads)
	case .Pbr:
		store_pbr_quads(fb.color, fb.hdr, fb.width, batch.shader, &batch.base, quads)
	}
	batch.count = 0
}

// Rasterizer user context for one triangle's quads.
@(private = "file")
Draw_Context :: struct {
	batch:    Quad_Batch,
	vertices: ^[3]raster.Clip_Vertex,
}

@(private = "file")
draw_quad_emit :: proc(ctx: ^Draw_Context, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	samples := quad_batch_samples(&ctx.batch)
	interpolate_quad(samples, ctx.vertices, quad.a)
	set0 := texture.quad_derivatives(samples.uv)
	derivatives := [2]texture.Quad_Derivatives{set0, set0}
	if ctx.batch.uses_uv1 {
		derivatives[1] = texture.quad_derivatives(samples.uv1)
	}
	quad_batch_add(&ctx.batch, {samples, derivatives, quad.visible_mask, quad_x, quad_y})
}

// Rasterizes one prepared triangle into the color and depth planes of `fb`,
// restricted to `region`.
rasterize_prepared :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	tri: ^Prepared_Triangle,
	shading: Shading,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	ctx: Draw_Context = ---
	quad_batch_init(&ctx.batch, fb, shader, shading)
	ctx.vertices = &tri.vertices
	raster.rasterize_triangle_quads(
		Draw_Context,
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		draw_quad_emit,
		region,
		hiz,
	)
	quad_batch_flush(&ctx.batch)
}

// Two fully visible opaque quads: four rows of two pixels.
@(private)
store_hdr_quads8 :: #force_inline proc(
	hdr: []f32,
	width: int,
	quads: []Shading_Quad,
	colors: Vec8x3,
) {
	upper := simd.to_array(simd.shuffle(colors.x, colors.y, 0, 8, 1, 9, 4, 12, 5, 13))
	lower := simd.to_array(simd.shuffle(colors.x, colors.y, 2, 10, 3, 11, 6, 14, 7, 15))
	blue := simd.to_array(colors.z)
	for quad, i in quads {
		k := 4 * i
		for red_green, row in ([2][8]f32{upper, lower}) {
			first := ((quad.y + row) * width + quad.x) * 3
			pixels := (^[6]f32)(raw_data(hdr[first:][:6]))
			pixels^ = {
				red_green[k],
				red_green[k + 1],
				blue[k + 2 * row],
				red_green[k + 2],
				red_green[k + 3],
				blue[k + 2 * row + 1],
			}
		}
	}
}
