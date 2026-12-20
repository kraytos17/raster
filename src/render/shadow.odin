package render

import "src:assets"
import "src:raster"
import "src:vmath"

Depth_Shader :: struct {
	model_view_projection: vmath.Mat4f,
}

depth_vertex :: proc(
	user: rawptr,
	position: vmath.Vec3f,
	uv: vmath.Vec2f,
	normal: vmath.Vec3f,
	tangent: vmath.Vec4f,
) -> raster.Clip_Vertex {
	shader := (^Depth_Shader)(user)
	world := vmath.Vec4f{position.x, position.y, position.z, 1}
	return raster.Clip_Vertex{pos = vmath.mul(shader.model_view_projection, world)}
}

@(private)
record_nothing :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {  }

// Rasterizes one prepared triangle's depth into the plane, restricted to
// `region`.
rasterize_shadow_setup :: proc(
	depth: []f32,
	size: int,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	raster.rasterize_triangle_quads(tri.setup, size, size, depth, nil, record_nothing, region, hiz)
}

// Rasterizes `mesh` from the light's point of view into `shadow`.
// Chunked prepare culls whole chunks in light space; diagnostics stay nil
// here (scoped to the visible camera pass). Returns false on a clip error.
render_shadow_map :: proc(
	shadow: ^Shadow_Map,
	light_view_projection: vmath.Mat4f,
	mesh: ^assets.Mesh,
	prepared: ^[dynamic]Prepared_Triangle,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3f = {},
	double_sided: bool = false,
) -> bool {
	shader := Depth_Shader {
		model_view_projection = light_view_projection,
	}

	ok := false
	if len(chunks) == 0 {
		ok = prepare_mesh(
			depth_vertex,
			&shader,
			mesh,
			SHADOW_MAP_SIZE,
			SHADOW_MAP_SIZE,
			1,
			prepared,
			nil,
			double_sided,
		)
	} else {
		ok = prepare_mesh_chunked(
			depth_vertex,
			&shader,
			mesh,
			SHADOW_MAP_SIZE,
			SHADOW_MAP_SIZE,
			1,
			light_view_projection,
			chunks,
			lod,
			prepared,
			nil,
			double_sided,
		)
	}
	if !ok {
		return false
	}

	shadow_map_clear(shadow)
	for &triangle in prepared {
		rasterize_shadow_setup(shadow.depth, SHADOW_MAP_SIZE, &triangle)
	}
	return true
}
