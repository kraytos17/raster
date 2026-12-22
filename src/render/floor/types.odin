package floor

import "src:assets"
import "src:raster"
import "src:vmath"

// Prepared triangle handed from mesh preparation to the floor shaders.
Prepared_Triangle :: struct {
	setup:    raster.Screen_Triangle,
	vertices: [3]raster.Clip_Vertex,
	draw:     u32, // index of the owning draw in a batched tiled pass
}

// Depth passes rasterize coverage and depth only.
Shadow_Triangle :: struct {
	setup: raster.Screen_Triangle,
}

Punctual_Kind :: enum u8 {
	Directional,
	Point,
	Spot,
}

Punctual_Light :: struct {
	radiance:     vmath.Vec3,
	position:     vmath.Vec3,
	direction:    vmath.Vec3,
	range:        f32,
	inner_cosine: f32,
	outer_cosine: f32,
	kind:         Punctual_Kind,
}

MAX_PUNCTUAL_LIGHTS :: 8
// Per-vertex tangent, or (1,0,0,1) when the mesh has no frames.
tangent_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.tangents) == len(mesh.positions) {
		return mesh.tangents[vertex]
	}
	return {1, 0, 0, 1}
}

// Per-vertex uv1, or (0,0) when the mesh has no uv1 data.
uv1_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec2 {
	if len(mesh.uv1s) == len(mesh.positions) {
		return mesh.uv1s[vertex]
	}
	return {0, 0}
}

// Per-vertex color, or white when the mesh carries no COLOR_0 data.
color_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.colors) == len(mesh.positions) {
		return mesh.colors[vertex]
	}
	return {1, 1, 1, 1}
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
	mesh: ^assets.Mesh,
	triangle_index: int,
	guard_band: f32,
	fan: ^raster.Clip_Fan,
	stats: ^Stats_Local = nil,
) -> bool {
	base := triangle_index * 3
	ia := int(mesh.indices[base])
	ib := int(mesh.indices[base + 1])
	ic := int(mesh.indices[base + 2])
	a := vertex_fn(
		user,
		mesh.positions[ia],
		mesh.uvs[ia],
		mesh.normals[ia],
		tangent_or_default(mesh, ia),
	)
	b := vertex_fn(
		user,
		mesh.positions[ib],
		mesh.uvs[ib],
		mesh.normals[ib],
		tangent_or_default(mesh, ib),
	)
	c := vertex_fn(
		user,
		mesh.positions[ic],
		mesh.uvs[ic],
		mesh.normals[ic],
		tangent_or_default(mesh, ic),
	)

	ua := uv1_or_default(mesh, ia)
	a.attrs[ATTR_UV1] = ua.x
	a.attrs[ATTR_UV1 + 1] = ua.y
	ub := uv1_or_default(mesh, ib)
	b.attrs[ATTR_UV1] = ub.x
	b.attrs[ATTR_UV1 + 1] = ub.y
	uc := uv1_or_default(mesh, ic)
	c.attrs[ATTR_UV1] = uc.x
	c.attrs[ATTR_UV1 + 1] = uc.y

	ca := color_or_default(mesh, ia)
	a.attrs[ATTR_COLOR] = ca.x
	a.attrs[ATTR_COLOR + 1] = ca.y
	a.attrs[ATTR_COLOR + 2] = ca.z
	a.attrs[ATTR_COLOR + 3] = ca.w

	cb := color_or_default(mesh, ib)
	b.attrs[ATTR_COLOR] = cb.x
	b.attrs[ATTR_COLOR + 1] = cb.y
	b.attrs[ATTR_COLOR + 2] = cb.z
	b.attrs[ATTR_COLOR + 3] = cb.w

	cc := color_or_default(mesh, ic)
	c.attrs[ATTR_COLOR] = cc.x
	c.attrs[ATTR_COLOR + 1] = cc.y
	c.attrs[ATTR_COLOR + 2] = cc.z
	c.attrs[ATTR_COLOR + 3] = cc.w
	if stats != nil {
		stats.source_triangles += 1
	}

	shared_reject := false
	err := raster.clip_triangle_into(a, b, c, guard_band, fan, &shared_reject)
	if err != .None {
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

	area :=
		(screen[1].x - screen[0].x) * (screen[2].y - screen[0].y) -
		(screen[1].y - screen[0].y) * (screen[2].x - screen[0].x)
	if area <= 0 {
		return
	}

	vertices[1], vertices[2] = vertices[2], vertices[1]
	screen[1], screen[2] = screen[2], screen[1]
	inverse_w[1], inverse_w[2] = inverse_w[2], inverse_w[1]
	reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
	for corner in 0 ..< 3 {
		for c in 0 ..< 3 {
			vertices[corner].attrs[ATTR_NORMAL + c] = -vertices[corner].attrs[ATTR_NORMAL + c]
			vertices[corner].attrs[ATTR_TANGENT + c] = -vertices[corner].attrs[ATTR_TANGENT + c]
		}
	}
}
