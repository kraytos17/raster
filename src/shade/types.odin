package shade

import "src:logs"
import meshes "src:mesh"
import "src:pbr"
import "src:raster"
import "src:texture"
import "src:vmath"

// Prepared triangle handed from mesh preparation to the floor shaders.
Prepared_Triangle :: struct {
	setup:    raster.Screen_Triangle,
	vertices: [3]raster.Clip_Vertex,
	draw:     u32, // index of the owning draw in a batched tiled pass
}

// A triangle of the camera pass before it is known to be visible. Most are not, so
// it only holds what it takes to find out; its edges and attributes come later.
Pending_Triangle :: struct {
	corners:   [6]i32, // x and y of each corner in sub-pixels, unless clipped
	inverse_w: [3]f32,
	z:         [3]f32, // reverse-Z depth of the corners
	bounds:    Pixel_Bounds,
	draw:      u32, // index of the owning draw
	source:    u32, // triangle of the mesh, or index into `list` if that is set
	list:      i16, // list of clipped triangles that holds the rest; -1 = none
	turned:    bool, // a back face turned to the front
}

// Half-open box around a triangle.
Pixel_Bounds :: struct {
	min_x, min_y, max_x, max_y: i32,
}

setup_bounds :: proc(setup: ^raster.Screen_Triangle) -> Pixel_Bounds {
	return {setup.min_x, setup.min_y, setup.max_x, setup.max_y}
}

triangle_bounds :: proc {
	prepared_bounds,
	pending_bounds,
	shadow_bounds,
}

@(private = "file")
prepared_bounds :: #force_inline proc(tri: ^Prepared_Triangle) -> Pixel_Bounds {
	return setup_bounds(&tri.setup)
}

@(private = "file")
pending_bounds :: #force_inline proc(tri: ^Pending_Triangle) -> Pixel_Bounds {
	return tri.bounds
}

@(private = "file")
shadow_bounds :: #force_inline proc(tri: ^Shadow_Triangle) -> Pixel_Bounds {
	return tri.bounds
}

// The attributes of an unclipped triangle, as preparing it in full gives them.
fetch_vertices :: proc(
	vertices: ^[3]raster.Clip_Vertex,
	shader: ^Shader,
	mesh: ^meshes.Mesh,
	tri: ^Pending_Triangle,
) {
	corners := [3]int{0, 2, 1} if tri.turned else [3]int{0, 1, 2}
	for corner, i in corners {
		index := int(mesh.indices[int(tri.source) * 3 + corner])
		vertices[i] = shade_source_vertex(Shader, vertex, shader, mesh, index)
		if tri.turned {
			turn_vertex(&vertices[i])
		}
	}
}

// Depth passes rasterize coverage and depth only. The edges are set up per tile,
// as they take three times the memory of this.
Shadow_Triangle :: struct {
	corners: [6]i32, // x and y of each corner in sub-pixels
	z:       [3]f32, // reverse-Z depth of the corners
	bounds:  Pixel_Bounds,
}

shadow_setup :: #force_inline proc(tri: ^Shadow_Triangle) -> raster.Screen_Triangle {
	// Only front faces are kept, so this cannot fail.
	setup, _ := raster.make_screen_triangle_fixed(tri.corners, {1, 1, 1}, tri.z)
	return setup
}

Punctual_Light :: struct {
	radiance:     vmath.Vec3,
	position:     vmath.Vec3,
	direction:    vmath.Vec3,
	range:        f32,
	inner_cosine: f32,
	outer_cosine: f32,
	kind:         pbr.Light_Kind,
}

MAX_PUNCTUAL_LIGHTS :: 8

// Per-vertex tangent, or (1,0,0,1) when the mesh has no frames.
tangent_or_default :: proc(mesh: ^meshes.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.tangents) == len(mesh.positions) {
		return mesh.tangents[vertex]
	}
	return {1, 0, 0, 1}
}

// Per-vertex uv1, or (0,0) when the mesh has no uv1 data.
uv1_or_default :: proc(mesh: ^meshes.Mesh, vertex: int) -> vmath.Vec2 {
	if len(mesh.uv1s) == len(mesh.positions) {
		return mesh.uv1s[vertex]
	}
	return {0, 0}
}

// Per-vertex color, or white when the mesh carries no COLOR_0 data.
color_or_default :: proc(mesh: ^meshes.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.colors) == len(mesh.positions) {
		return mesh.colors[vertex]
	}
	return {1, 1, 1, 1}
}

// Runs the vertex stage for one mesh vertex and fills the attributes it does
// not take.
shade_source_vertex :: #force_inline proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^meshes.Mesh,
	index: int,
) -> raster.Clip_Vertex {
	vertex := vertex_fn(
		user,
		mesh.positions[index],
		mesh.uvs[index],
		mesh.normals[index],
		tangent_or_default(mesh, index),
	)

	uv1 := uv1_or_default(mesh, index)
	vertex.attrs[ATTR_UV1] = uv1.x
	vertex.attrs[ATTR_UV1 + 1] = uv1.y
	color := color_or_default(mesh, index)
	vertex.attrs[ATTR_COLOR] = color.x
	vertex.attrs[ATTR_COLOR + 1] = color.y
	vertex.attrs[ATTR_COLOR + 2] = color.z
	vertex.attrs[ATTR_COLOR + 3] = color.w
	return vertex
}

// Vertex fetch, finite check, and clip for one source triangle.
clip_source_triangle :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^meshes.Mesh,
	triangle_index: int,
	guard_band: f32,
	fan: ^raster.Clip_Fan,
	stats: ^Stats_Local = nil,
) -> bool {
	base := triangle_index * 3
	a := shade_source_vertex(Ctx, vertex_fn, user, mesh, int(mesh.indices[base]))
	b := shade_source_vertex(Ctx, vertex_fn, user, mesh, int(mesh.indices[base + 1]))
	c := shade_source_vertex(Ctx, vertex_fn, user, mesh, int(mesh.indices[base + 2]))
	if stats != nil {
		stats.source_triangles += 1
	}

	shared_reject := false
	err := raster.clip_triangle_into(a, b, c, guard_band, fan, &shared_reject)
	if err != .None {
		logs.error(
			.Render,
			"triangle %d of %d cannot be clipped: %v, corners %v %v %v (x y z w), guard band %v",
			triangle_index,
			len(mesh.indices) / 3,
			err,
			a.pos,
			b.pos,
			c.pos,
			guard_band,
		)
		return false
	}
	if stats != nil {
		if shared_reject {
			stats.frustum_rejected_triangles += 1
		} else {
			stats.clipped_triangles += 1
		}
	}
	return true
}

SCENE_AMBIENT :: 0.4

SCENE_SUN_SCALE :: 0.6

// Double-sided fixup: a back-facing triangle (positive shoelace area in
// y-down screen space, mirroring make_screen_triangle_points) is swapped
// to front-facing and its normals/tangents negated so shading faces the
// viewer. No-op when single-sided or already front-facing.
fixup_backfacing :: proc(
	vertices: ^[3]raster.Clip_Vertex,
	screen: ^[3]raster.Screen_Point,
	inverse_w, reverse_z: ^[3]f32,
	double_sided: bool,
) {
	if !double_sided {
		return
	}

	area := raster.signed_area(screen^)
	if area <= 0 {
		return
	}

	vertices[1], vertices[2] = vertices[2], vertices[1]
	screen[1], screen[2] = screen[2], screen[1]
	inverse_w[1], inverse_w[2] = inverse_w[2], inverse_w[1]
	reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
	for &vertex in vertices {
		turn_vertex(&vertex)
	}
}

// Makes a vertex of a back face shade as seen from behind.
@(private = "file")
turn_vertex :: #force_inline proc(vertex: ^raster.Clip_Vertex) {
	for c in 0 ..< 3 {
		vertex.attrs[ATTR_NORMAL + c] = -vertex.attrs[ATTR_NORMAL + c]
		vertex.attrs[ATTR_TANGENT + c] = -vertex.attrs[ATTR_TANGENT + c]
	}
}

// Texture lookups of one quad. Material textures usually share size and
// coordinates, hence the cache.
@(private)
Quad_Textures :: struct {
	uvs:         [2][2][4]f32, // u and v of each texture coordinate set
	derivatives: [2]texture.Quad_Derivatives, // by coordinate set
	mixed:       ^[2]texture.Lane_Derivatives, // as in Shading_Quad
	footprints:  texture.Footprint_Cache,
}

// Per-render counters (plain u64: the serial path is single-threaded and tiled
// merges happen at the worker-completion barrier, never concurrently). Field
// order matches the bench print order.
Stats :: struct {
	using local:                   Stats_Local,
	hiz_culled_camera_submissions: u64,
}

diagnostics_reset :: proc(diagnostics: ^Stats) {
	diagnostics^ = {}
}

Stats_Local :: struct {
	source_triangles:                u64,
	frustum_rejected_triangles:      u64,
	clipped_triangles:               u64,
	prepared_triangles:              u64,
	rasterized_triangle_submissions: u64,
	source_chunks:                   u64,
	frustum_rejected_chunks:         u64,
}

diagnostics_merge :: proc(local: ^Stats_Local, target: ^Stats) {
	if target == nil {
		return
	}

	target.source_triangles += local.source_triangles
	target.frustum_rejected_triangles += local.frustum_rejected_triangles
	target.clipped_triangles += local.clipped_triangles
	target.prepared_triangles += local.prepared_triangles
	target.rasterized_triangle_submissions += local.rasterized_triangle_submissions
	target.source_chunks += local.source_chunks
	target.frustum_rejected_chunks += local.frustum_rejected_chunks
}
