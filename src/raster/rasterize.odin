package raster

import "base:intrinsics"
import "core:simd"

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

// One edge function at the four pixels of a quad, in Quad_Barycentrics order.
@(private = "file")
Edge4 :: #simd[4]i64

// Depth-tests one covered quad and emits it if any pixel stays visible. `e1`
// and `e2` are the unbiased values of the last two edges.
@(private = "file")
shade_covered_quad :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	depth: []f32,
	viewport_width: int,
	quad_x, quad_y: int,
	e1, e2: Edge4,
	coverage: u32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, quad_x, quad_y: int, quad: ^Quad_Barycentrics),
	hiz: ^HiZ_Pyramid,
	write_depth: bool,
) {
	F32x4 :: simd.f32x4
	// Unbiased barycentrics: l0 = E12 / area, l1 = E20 / area, l2 = 1 - l0 - l1.
	l0 := F32x4(e1) * F32x4(tri.inv_area)
	l1 := F32x4(e2) * F32x4(tri.inv_area)
	l2 := 1 - (l0 + l1)
	visible := coverage
	if depth != nil {
		// Reverse-Z early depth: nearer (larger) wins; losing corners are hidden.
		z := simd.to_array(
			l0 * F32x4(tri.z_ndc[0]) + l1 * F32x4(tri.z_ndc[1]) + l2 * F32x4(tri.z_ndc[2]),
		)
		for corner in 0 ..< 4 {
			if coverage & (1 << uint(corner)) == 0 {
				continue
			}

			x, y := quad_x + (corner & 1), quad_y + (corner >> 1)
			stored := &depth[y * viewport_width + x]
			if z[corner] <= stored^ {
				visible &= ~(1 << uint(corner))
			} else if write_depth {
				stored^ = z[corner]
				if hiz != nil {
					depth_hierarchy_update_pixel(hiz, x, y, z[corner])
				}
			}
		}
		if visible == 0 {
			return
		}
	}
	if emit == nil {
		return
	}

	quad := Quad_Barycentrics {
		l             = {l0, l1, l2},
		coverage_mask = coverage,
		visible_mask  = visible,
	}
	weighted := [3]F32x4 {
		l0 * F32x4(tri.inv_w[0]),
		l1 * F32x4(tri.inv_w[1]),
		l2 * F32x4(tri.inv_w[2]),
	}

	w_recip := weighted[0] + weighted[1] + weighted[2]
	w := 1 / w_recip
	quad.a = {weighted[0] * w, weighted[1] * w, weighted[2] * w}
	// Corners outside the triangle can lie behind the eye. They repeat the first
	// visible corner, or zero if that one is unusable too.
	valid :=
		simd.lanes_gt(w_recip, F32x4(F32_MIN_NORMAL)) & simd.lanes_le(w_recip, F32x4(max(f32)))
	if simd.reduce_and(valid) == 0 {
		fallback := intrinsics.count_trailing_zeros(visible)
		for weights in ([2]^[3]F32x4{&quad.l, &quad.a}) {
			for &weight in weights {
				usable := simd.select(valid, weight, F32x4(0))
				weight = simd.select(valid, usable, F32x4(simd.to_array(usable)[fallback]))
			}
		}
	}
	emit(user, quad_x, quad_y, &quad)
}

// Walks every quad overlapping the triangle's box clamped to the viewport
// and `region`. depth, when non-nil, is a row-major reverse-Z plane of
// viewport_width. With a nil emit only depth is written. Without write_depth
// the plane is only tested against.
rasterize_triangle_quads :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	viewport_width, viewport_height: int,
	depth: []f32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, quad_x, quad_y: int, quad: ^Quad_Barycentrics),
	region: Raster_Region = FULL_REGION,
	hiz: ^HiZ_Pyramid = nil,
	write_depth := true,
) {
	x_begin := max(int(tri.min_x), 0, min(region.min_x, viewport_width))
	y_begin := max(int(tri.min_y), 0, min(region.min_y, viewport_height))
	x_end := min(int(tri.max_x), viewport_width, min(region.max_x, viewport_width))
	y_end := min(int(tri.max_y), viewport_height, min(region.max_y, viewport_height))
	if x_begin >= x_end || y_begin >= y_end {
		return
	}

	quad_x_begin, quad_y_begin := x_begin &~ 1, y_begin &~ 1
	column_offset := i64(quad_x_begin - int(tri.min_x))
	row_offset := i64(quad_y_begin - int(tri.min_y))
	// A pixel is covered when every biased edge value is <= 0. One less is
	// stored, so that covered pixels are the negative ones.
	offsets, row, step_x, step_y: [3]Edge4
	#unroll for edge in 0 ..< 3 {
		dx, dy := tri.step_x[edge], tri.step_y[edge]
		offsets[edge] = Edge4(tri.bias[edge] - 1)
		first := tri.row_start[edge] + dx * column_offset + dy * row_offset
		row[edge] = Edge4{first, first + dx, first + dy, first + dx + dy} + offsets[edge]
		step_x[edge], step_y[edge] = Edge4(2 * dx), Edge4(2 * dy)
	}
	for quad_y := quad_y_begin; quad_y < y_end; quad_y += 2 {
		inside_y: u32 = 0b1111 if quad_y + 1 < y_end else 0b0011
		edges := row
		for quad_x := quad_x_begin; quad_x < x_end; quad_x += 2 {
			inside_x: u32 = 0b1111 if quad_x + 1 < x_end else 0b0101
			signs := simd.extract_msbs(edges[0] & edges[1] & edges[2])
			coverage := u32(transmute(u8)signs) & inside_x & inside_y
			if coverage != 0 {
				shade_covered_quad(
					Ctx,
					tri,
					depth,
					viewport_width,
					quad_x,
					quad_y,
					edges[1] - offsets[1],
					edges[2] - offsets[2],
					coverage,
					user,
					emit,
					hiz,
					write_depth,
				)
			}
			#unroll for edge in 0 ..< 3 {
				edges[edge] += step_x[edge]
			}
		}
		#unroll for edge in 0 ..< 3 {
			row[edge] += step_y[edge]
		}
	}
}

@(private)
pixel_adapter :: proc(user: ^Pixel_Sink, quad_x, quad_y: int, quad: ^Quad_Barycentrics) {
	sink := user
	l, a := transmute([3][4]f32)quad.l, transmute([3][4]f32)quad.a
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}
		weights := Pixel_Barycentrics {
			l0 = l[0][lane],
			l1 = l[1][lane],
			l2 = l[2][lane],
			a0 = a[0][lane],
			a1 = a[1][lane],
			a2 = a[2][lane],
		}
		sink.fn(sink.user, quad_x + (lane & 1), quad_y + (lane >> 1), weights)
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
