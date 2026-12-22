package tiled

import "src:assets"
import "src:raster"
import "src:render/floor"
import "src:render/meshprep"
import "src:vmath"

Depth_Shader :: struct {
	model_view_projection: vmath.Mat4,
}

depth_vertex :: proc(
	shader: ^Depth_Shader,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	world := vmath.Vec4{position.x, position.y, position.z, 1}
	return raster.Clip_Vertex{pos = vmath.mul(shader.model_view_projection, world)}
}

@(private)
record_nothing :: proc(user: ^int, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {  }

// Rasterizes one prepared triangle's depth into the plane, restricted to
// `region`.
rasterize_shadow_setup :: proc(
	depth: []f32,
	size: int,
	setup: raster.Screen_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	raster.rasterize_triangle_quads(
		int,
		setup,
		size,
		size,
		depth,
		nil,
		record_nothing,
		region,
		hiz,
	)
}

// Rasterizes `mesh` from the light's point of view into `shadow`.
// Chunked prepare culls whole chunks in light space; diagnostics stay nil
// here (scoped to the visible camera pass). Returns false on a clip error.
shadow_map :: proc(
	shadow: ^floor.Shadow_Map,
	light_view_projection: vmath.Mat4,
	mesh: ^assets.Mesh,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
	double_sided: bool = false,
) -> bool {
	shader := Depth_Shader {
		model_view_projection = light_view_projection,
	}

	ok := false
	if len(chunks) == 0 {
		ok = meshprep.prepare_mesh(
			Depth_Shader,
			depth_vertex,
			&shader,
			mesh,
			floor.SHADOW_MAP_SIZE,
			floor.SHADOW_MAP_SIZE,
			1,
			prepared,
			nil,
			double_sided,
		)
	} else {
		ok = meshprep.prepare_mesh_chunked(
			Depth_Shader,
			depth_vertex,
			&shader,
			mesh,
			floor.SHADOW_MAP_SIZE,
			floor.SHADOW_MAP_SIZE,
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

	floor.shadow_map_clear(shadow)
	for &triangle in prepared {
		rasterize_shadow_setup(shadow.depth, floor.SHADOW_MAP_SIZE, triangle.setup)
	}
	return true
}
