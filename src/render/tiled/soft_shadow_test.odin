package tiled

import "core:testing"
import "src:assets"
import "src:render/floor"
import "src:vmath"

@(private = "file")
append_quad :: proc(mesh: ^assets.Mesh, low, high: [2]f32, z, scale: f32) {
	first := u32(len(mesh.positions))
	corners := [4]vmath.Vec3 {
		{low.x, low.y, z},
		{high.x, low.y, z},
		{high.x, high.y, z},
		{low.x, high.y, z},
	}
	for corner in corners {
		append(&mesh.positions, corner * scale)
		append(&mesh.normals, vmath.Vec3{0, 0, 1})
		append(&mesh.uvs, vmath.Vec2{0, 0})
	}
	append(&mesh.indices, first, first + 1, first + 2, first, first + 2, first + 3)
}

// The map follows the scene, so a shadow falls in the same place whether the
// model is centimetres or hundreds of metres across.
@(test)
test_soft_shadow_map_fits_any_scene_size :: proc(t: ^testing.T) {
	state: Tile_Render_State
	testing.expect(t, tile_render_state_init(&state, 2), "state init")
	defer tile_render_state_destroy(&state)
	for scale in ([]f32{0.01, 1, 300}) {
		mesh: assets.Mesh
		defer assets.mesh_destroy(&mesh)
		append_quad(&mesh, {-1, -1}, {1, 1}, 0, scale)
		append_quad(&mesh, {0, -1}, {1, 1}, 0.5, scale)
		casters := [1]Shadow_Caster{{mesh = &mesh}}
		testing.expect(t, soft_shadow_map_tiled(&state, {0, 0, 1}, casters[:]), "map renders")
		visibility_at :: proc(shadow: ^floor.Soft_Shadow, x, scale: f32) -> f32 {
			clip := vmath.mul(shadow.view, vmath.Vec4{x * scale, 0.1 * scale, 0, 1})
			return floor.soft_shadow_visibility(shadow, clip, {0, 0, 1}, {0, 0, 1})
		}
		testing.expect_value(t, visibility_at(&state.soft_shadow, -0.5, scale), f32(1))
		testing.expect_value(t, visibility_at(&state.soft_shadow, 0.5, scale), f32(0))
		edge := visibility_at(&state.soft_shadow, 0, scale)
		testing.expectf(t, edge > 0.3 && edge < 0.7, "scale %v: edge visibility %v", scale, edge)
	}
}

@(test)
test_soft_shadow_view_contains_every_caster :: proc(t: ^testing.T) {
	mesh: assets.Mesh
	defer assets.mesh_destroy(&mesh)
	state: u32 = 7
	for _ in 0 ..< 200 {
		point: vmath.Vec3
		for &coordinate in point {
			state = state * 1664525 + 1013904223
			coordinate = f32(state >> 8) / (1 << 24) * 3 + 40
		}
		append(&mesh.positions, point)
	}
	casters := [1]Shadow_Caster{{mesh = &mesh}}
	// Room for the filter radius and the normal offset, in clip units.
	limit := 1 - f32(2 * (4 + 2)) / floor.SOFT_SHADOW_SIZE
	for sun in ([]vmath.Vec3{{0, 3, 4}, {0, 1, 0}, {0, -1, 0}, {1, 0, 0}, {-2, 1, -3}}) {
		view, _ := soft_shadow_view(vmath.normalize(sun), casters[:])
		for point in mesh.positions {
			clip := vmath.mul(view, vmath.Vec4{point.x, point.y, point.z, 1})
			inside := abs(clip.x) < limit && abs(clip.y) < limit && clip.z > 0 && clip.z < 1
			testing.expectf(t, inside, "sun %v: %v maps to %v", sun, point, clip)
		}
	}
	empty, _ := soft_shadow_view({0, 0, 1}, nil)
	testing.expect_value(t, empty[3].w, f32(1))
	testing.expect(t, empty[0].x > 0, "no casters still gives a usable view")
}
