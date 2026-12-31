package raster_fuzz

import common "../common"
import "src:raster"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

Emit_Ctx :: struct {
	count: int,
}

emit_quad :: proc(ctx: ^Emit_Ctx, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	_ = quad
	common.require(
		quad_x >= 0 && quad_x < 64 && quad_y >= 0 && quad_y < 64,
		"emitted quad in viewport",
	)
	ctx.count += 1
}

target :: proc(data: []byte) {
	r := common.reader(data)
	vertex :: proc(r: ^common.Reader) -> raster.Clip_Vertex {
		v: raster.Clip_Vertex
		v.pos = {
			common.f32_value(r, -3, 3),
			common.f32_value(r, -3, 3),
			common.f32_value(r, -1, 2),
			common.f32_value(r, -1, 3),
		}
		for &attr in v.attrs {
			attr = common.f32_value(r, -2, 2)
		}
		return v
	}

	a, b, c := vertex(&r), vertex(&r), vertex(&r)
	guard := common.f32_value(&r, 1, 8)
	fan: raster.Clip_Fan
	err := raster.clip_triangle_into(a, b, c, guard, &fan)
	if err != .None {
		return
	}

	common.require(fan.count <= 10, "clip fan within capacity")
	depth := make([]f32, 64 * 64)
	defer delete(depth)
	for tri in 0 ..< fan.count {
		verts := fan.triangles[tri]
		for v in verts {
			common.require(v.pos.w > 0, "survivor in front")
			tolerance := -0.001 * (1 + abs(v.pos.w))
			for plane in raster.Clip_Plane {
				common.require(
					raster.clip_plane_distance(v.pos, plane, guard) >= tolerance,
					"survivor inside planes",
				)
			}
		}

		points: [3]raster.Screen_Point
		inv_w: [3]f32
		z_ndc: [3]f32
		for v, i in verts {
			inv_w[i] = 1 / v.pos.w
			points[i] = {
				(v.pos.x * inv_w[i] * 0.5 + 0.5) * 64,
				(0.5 - v.pos.y * inv_w[i] * 0.5) * 64,
			}
			z_ndc[i] = v.pos.z * inv_w[i]
		}

		tri2, setup_err := raster.make_screen_triangle_points(points, inv_w, z_ndc)
		if setup_err != .None {
			continue
		}

		ctx := Emit_Ctx{}
		raster.rasterize_triangle_quads(Emit_Ctx, tri2, 64, 64, depth, &ctx, emit_quad)
	}
}
