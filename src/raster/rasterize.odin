package raster

import "base:intrinsics"
import simd "core:simd"
import "src:wide"

// Half-open pixel region restricting the quad walk. Tiles partition the
// framebuffer into disjoint regions so workers never share a pixel; the
// walk stays on the global even-quad grid, keeping helper-lane derivatives
// identical across tile boundaries.
Raster_Region :: struct {
	min_x, min_y: int,
	max_x, max_y: int,
}

// Unrestricted walk: clamped to the viewport below.
FULL_REGION :: Raster_Region{0, 0, max(int), max(int)}

// Per-visible-pixel callback in raw form, used only inside
// rasterize_triangle's adapter instantiation below.
Pixel_Emit_Raw :: proc(user: rawptr, x, y: int, bary: Pixel_Barycentrics)

// Per-visible-pixel callback, built on the quad walk by rasterize_triangle.
Pixel_Sink :: struct {
	fn:   Pixel_Emit_Raw,
	user: rawptr,
}

@(private)
shade_covered_quad :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	depth: []f32,
	viewport_width: int,
	quad_x, quad_y: int,
	weights: ^[4][3]f32,
	coverage: u32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, quad_x, quad_y: int, quad: ^Quad_Barycentrics),
	hiz: ^HiZ_Pyramid = nil,
) {
	visible := coverage
	depth_write_mask: u32
	depth_write_values: [4]f32
	if depth != nil {
		// Reverse-Z early depth: nearer (larger) wins; losing corners are hidden.
		for corner in 0 ..< 4 {
			if coverage & (1 << uint(corner)) == 0 {
				continue
			}

			corner_x := quad_x + (corner & 1)
			corner_y := quad_y + (corner >> 1)
			z_pixel :=
				weights[corner][0] * tri.z_ndc[0] +
				weights[corner][1] * tri.z_ndc[1] +
				weights[corner][2] * tri.z_ndc[2]
			index := corner_y * viewport_width + corner_x
			if z_pixel > depth[index] {
				depth[index] = z_pixel
				depth_write_mask |= 1 << uint(corner)
				depth_write_values[corner] = z_pixel
			} else {
				visible &= ~(1 << uint(corner))
			}
		}
		if hiz != nil {
			for corner in 0 ..< 4 {
				if depth_write_mask & (1 << uint(corner)) == 0 {
					continue
				}
				depth_hierarchy_update_pixel(
					hiz,
					quad_x + (corner & 1),
					quad_y + (corner >> 1),
					depth_write_values[corner],
				)
			}
		}
		if visible == 0 {
			return
		}
	}

	quad: Quad_Barycentrics
	quad.coverage_mask = coverage
	quad.visible_mask = visible
	fallback := intrinsics.count_trailing_zeros(visible)
	valid_lane: [4]bool
	for corner in 0 ..< 4 {
		l0 := weights[corner][0]
		l1 := weights[corner][1]
		l2 := weights[corner][2]
		w_recip := l0 * tri.inv_w[0] + l1 * tri.inv_w[1] + l2 * tri.inv_w[2]
		if is_finite_f32(w_recip) && w_recip > F32_MIN_NORMAL {
			w_pixel := 1 / w_recip
			quad.lanes[corner] = Pixel_Barycentrics {
				l0 = l0,
				l1 = l1,
				l2 = l2,
				a0 = l0 * tri.inv_w[0] * w_pixel,
				a1 = l1 * tri.inv_w[1] * w_pixel,
				a2 = l2 * tri.inv_w[2] * w_pixel,
			}
			valid_lane[corner] = is_finite_f32(w_pixel)
		}
	}
	for corner in 0 ..< 4 {
		if !valid_lane[corner] {
			quad.lanes[corner] = quad.lanes[fallback]
		}
	}
	emit(user, quad_x, quad_y, &quad)
}

@(private)
rasterize_wide_pair :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	depth: []f32,
	viewport_width: int,
	corner_edges: ^[4][3]i64,
	quad_accumulator: ^[3]i64,
	quad_x, quad_y: int,
	user: ^Ctx,
	emit: proc(user: ^Ctx, quad_x, quad_y: int, quad: ^Quad_Barycentrics),
	hiz: ^HiZ_Pyramid = nil,
) -> bool {
	b_edges: [4][3]i64
	for edge in 0 ..< 3 {
		base := quad_accumulator^[edge] + 2 * tri.step_x[edge]
		b_edges[0][edge] = base
		b_edges[1][edge] = base + tri.step_x[edge]
		b_edges[2][edge] = base + tri.step_y[edge]
		b_edges[3][edge] = b_edges[1][edge] + tri.step_y[edge]
	}

	coverage_b: u32
	if region_is_trivially_covered(
		tri,
		i32(quad_x + 2),
		i32(quad_y),
		i32(quad_x + 4),
		i32(quad_y + 2),
	) {
		coverage_b = 0xF
	} else {
		if covers_pixel(b_edges[0], tri.bias) {
			coverage_b |= 0x1
		}
		if covers_pixel(b_edges[1], tri.bias) {
			coverage_b |= 0x2
		}
		if covers_pixel(b_edges[2], tri.bias) {
			coverage_b |= 0x4
		}
		if covers_pixel(b_edges[3], tri.bias) {
			coverage_b |= 0x8
		}
	}

	e1, e2: [8]f32
	for corner in 0 ..< 4 {
		e1[corner] = f32(corner_edges^[corner][1])
		e2[corner] = f32(corner_edges^[corner][2])
		e1[corner + 4] = f32(b_edges[corner][1])
		e2[corner + 4] = f32(b_edges[corner][2])
	}

	l0, l1, l2 := wide.barycentric_weights8(
		transmute(simd.f32x8)e1,
		transmute(simd.f32x8)e2,
		tri.inv_area,
	)

	a0 := transmute([8]f32)l0
	a1 := transmute([8]f32)l1
	a2 := transmute([8]f32)l2
	weights_a, weights_b: [4][3]f32
	for corner in 0 ..< 4 {
		weights_a[corner] = {a0[corner], a1[corner], a2[corner]}
		weights_b[corner] = {a0[corner + 4], a1[corner + 4], a2[corner + 4]}
	}

	coverage_a: u32
	if covers_pixel(corner_edges^[0], tri.bias) {
		coverage_a |= 0x1
	}
	if covers_pixel(corner_edges^[1], tri.bias) {
		coverage_a |= 0x2
	}
	if covers_pixel(corner_edges^[2], tri.bias) {
		coverage_a |= 0x4
	}
	if covers_pixel(corner_edges^[3], tri.bias) {
		coverage_a |= 0x8
	}
	if coverage_a == 0 && coverage_b == 0 {
		for edge in 0 ..< 3 {
			quad_accumulator^[edge] += 4 * tri.step_x[edge]
		}
		return true
	}
	if coverage_a != 0 {
		shade_covered_quad(
			Ctx,
			tri,
			depth,
			viewport_width,
			quad_x,
			quad_y,
			&weights_a,
			coverage_a,
			user,
			emit,
			hiz,
		)
	}
	if coverage_b != 0 {
		shade_covered_quad(
			Ctx,
			tri,
			depth,
			viewport_width,
			quad_x + 2,
			quad_y,
			&weights_b,
			coverage_b,
			user,
			emit,
			hiz,
		)
	}
	for edge in 0 ..< 3 {
		quad_accumulator^[edge] += 4 * tri.step_x[edge]
	}
	return true
}

// Walks every quad overlapping the triangle's box clamped to the viewport
// and `region`. depth, when non-nil, is a row-major reverse-Z plane of
// viewport_width.
rasterize_triangle_quads :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	viewport_width, viewport_height: int,
	depth: []f32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, quad_x, quad_y: int, quad: ^Quad_Barycentrics),
	region: Raster_Region = FULL_REGION,
	hiz: ^HiZ_Pyramid = nil,
) {
	x_begin := max(int(tri.min_x), 0, min(region.min_x, viewport_width))
	y_begin := max(int(tri.min_y), 0, min(region.min_y, viewport_height))
	x_end := min(int(tri.max_x), viewport_width, min(region.max_x, viewport_width))
	y_end := min(int(tri.max_y), viewport_height, min(region.max_y, viewport_height))
	if x_begin >= x_end || y_begin >= y_end {
		return
	}

	quad_x_begin := x_begin &~ 1
	quad_y_begin := y_begin &~ 1
	use_wide_pairs := wide.cpu_has_avx2()
	// Advance the row accumulators from the box origin to the first aligned
	// quad, so edges never need re-evaluation.
	column_offset := i64(quad_x_begin - int(tri.min_x))
	row_offset := i64(quad_y_begin - int(tri.min_y))
	row_accumulator: [3]i64
	for edge in 0 ..< 3 {
		row_accumulator[edge] =
			tri.row_start[edge] + tri.step_x[edge] * column_offset + tri.step_y[edge] * row_offset
	}
	for quad_y := quad_y_begin; quad_y < y_end; quad_y += 2 {
		quad_height := min(2, y_end - quad_y)
		quad_accumulator := row_accumulator
		for quad_x := quad_x_begin; quad_x < x_end; quad_x += 2 {
			quad_width := min(2, x_end - quad_x)
			// Corner order: 0 = (x, y), 1 = (x+1, y), 2 = (x, y+1), 3 = (x+1, y+1).
			corner_edges: [4][3]i64
			corner_edges[0] = quad_accumulator
			for edge in 0 ..< 3 {
				corner_edges[1][edge] = quad_accumulator[edge] + tri.step_x[edge]
				corner_edges[2][edge] = quad_accumulator[edge] + tri.step_y[edge]
				corner_edges[3][edge] = corner_edges[1][edge] + tri.step_y[edge]
			}
			// AVX2 wide pair: two adjacent full quads share one 8-wide
			// barycentric derivation, then re-enter the same per-quad
			// shader.
			if use_wide_pairs &&
			   quad_width == 2 &&
			   quad_height == 2 &&
			   x_end - quad_x >= 4 &&
			   quad_x >= x_begin &&
			   quad_y >= y_begin {
				if rasterize_wide_pair(
					Ctx,
					tri,
					depth,
					viewport_width,
					&corner_edges,
					&quad_accumulator,
					quad_x,
					quad_y,
					user,
					emit,
					hiz,
				) {
					quad_x += 2
					continue
				}
			}

			coverage: u32
			if covers_pixel(corner_edges[0], tri.bias) {
				coverage |= 0x1
			}
			if quad_width == 2 && covers_pixel(corner_edges[1], tri.bias) {
				coverage |= 0x2
			}
			if quad_height == 2 && covers_pixel(corner_edges[2], tri.bias) {
				coverage |= 0x4
			}
			if quad_width == 2 && quad_height == 2 && covers_pixel(corner_edges[3], tri.bias) {
				coverage |= 0x8
			}
			if coverage == 0 {
				for edge in 0 ..< 3 {
					quad_accumulator[edge] += 2 * tri.step_x[edge]
				}
				continue
			}

			// Unbiased barycentrics: l0 = E12 / area, l1 = E20 / area, l2 = 1 - l0 - l1.
			weights: [4][3]f32
			for corner in 0 ..< 4 {
				l0 := f32(corner_edges[corner][1]) * tri.inv_area
				l1 := f32(corner_edges[corner][2]) * tri.inv_area
				weights[corner] = {l0, l1, 1 - (l0 + l1)}
			}

			shade_covered_quad(
				Ctx,
				tri,
				depth,
				viewport_width,
				quad_x,
				quad_y,
				&weights,
				coverage,
				user,
				emit,
				hiz,
			)
			for edge in 0 ..< 3 {
				quad_accumulator[edge] += 2 * tri.step_x[edge]
			}
		}
		for edge in 0 ..< 3 {
			row_accumulator[edge] += 2 * tri.step_y[edge]
		}
	}
}

@(private)
pixel_adapter :: proc(user: ^Pixel_Sink, quad_x, quad_y: int, quad: ^Quad_Barycentrics) {
	sink := user
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}
		sink.fn(sink.user, quad_x + (lane & 1), quad_y + (lane >> 1), quad.lanes[lane])
	}
}

// Pixel-level entry: calls emit once per visible covered pixel, quad by quad.
// The typed user/emit pair crosses into the raw Pixel_Sink adapter at this
// single documented cast; the quad seam above stays fully typed.
rasterize_triangle :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	viewport_width, viewport_height: int,
	depth: []f32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, x, y: int, bary: Pixel_Barycentrics),
	region: Raster_Region = FULL_REGION,
) {
	sink := Pixel_Sink {
		fn   = cast(Pixel_Emit_Raw)emit,
		user = user,
	}
	rasterize_triangle_quads(
		Pixel_Sink,
		tri,
		viewport_width,
		viewport_height,
		depth,
		&sink,
		pixel_adapter,
		region,
	)
}
