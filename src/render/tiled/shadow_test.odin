package tiled

import "core:testing"
import "src:assets"
import "src:render/floor"
import "src:vmath"

@(private = "file")
make_triangle_mesh :: proc(z: f32) -> assets.Mesh {
	mesh: assets.Mesh
	append(
		&mesh.positions,
		vmath.Vec3{-0.5, -0.5, z},
		vmath.Vec3{0.5, -0.5, z},
		vmath.Vec3{0, 0.5, z},
	)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0.5, 1})
	append(&mesh.indices, 0, 1, 2)
	return mesh
}

@(test)
test_shadow_pass_writes_reverse_z_depth_inside_triangle :: proc(t: ^testing.T) {
	// Orthographic reverse-Z (n=2, f=4): view z = -2 maps to depth 1.
	light := vmath.ortho_reverse_z(-1, 1, -1, 1, 2, 4)
	mesh := make_triangle_mesh(-2)
	defer assets.mesh_destroy(&mesh)

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	testing.expect(t, shadow_map(&shadow, light, &mesh, &prepared), "shadow pass ok")
	testing.expect_value(t, len(prepared), 1)

	covered := 0
	for value in shadow.depth {
		if value != 0 {
			testing.expect_value(t, value, f32(1))
			covered += 1
		}
	}
	testing.expect(t, covered > 0, "triangle covers texels")
}

// The tiled depth-only prepare must write the same map as the serial pass for
// inside, clipped and back-facing triangles.
@(test)
test_tiled_shadow_map_matches_serial :: proc(t: ^testing.T) {
	mesh: assets.Mesh
	defer assets.mesh_destroy(&mesh)
	far := f32(floor.SHADOW_HALF_EXTENT) * 3
	append(
		&mesh.positions,
		vmath.Vec3{-0.4, -0.4, 0},
		vmath.Vec3{0.4, -0.4, 0},
		vmath.Vec3{0, 0.4, 0},
		vmath.Vec3{-far, -far, -0.5},
		vmath.Vec3{far, -far, -0.5},
		vmath.Vec3{0, far, -0.5},
		vmath.Vec3{0.5, 0.5, 0.5},
		vmath.Vec3{0.7, 0.9, 0.5},
		vmath.Vec3{0.9, 0.5, 0.5},
	)
	for _ in mesh.positions {
		append(&mesh.normals, vmath.Vec3{0, 0, 1})
		append(&mesh.uvs, vmath.Vec2{})
	}
	append(&mesh.indices, 0, 1, 2, 3, 4, 5, 6, 7, 8)

	light := scene_light_view_projection()
	serial := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&serial)
	tiled_map := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&tiled_map)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	for workers in ([]int{1, 4}) {
		state: Tile_Render_State
		testing.expect(t, tile_render_state_init(&state, workers), "state init")
		defer tile_render_state_destroy(&state)
		for double_sided in ([]bool{false, true}) {
			testing.expect(
				t,
				shadow_map(&serial, light, &mesh, &prepared, double_sided = double_sided),
				"serial pass",
			)
			testing.expect(
				t,
				shadow_map_tiled(
					&tiled_map,
					light,
					&mesh,
					&state,
					double_sided = double_sided,
				),
				"tiled pass",
			)
			differing, covered := 0, 0
			for value, i in serial.depth {
				if value != tiled_map.depth[i] {
					differing += 1
				}
				if value != 0 {
					covered += 1
				}
			}
			testing.expect_value(t, differing, 0)
			testing.expect(t, covered > 0, "triangles cover texels")
		}
	}
}

@(test)
test_shadow_pass_far_triangle_writes_nothing :: proc(t: ^testing.T) {
	// View z = -4 is the far plane: depth 0, which fails the strict test
	// against the zero clear value, so the map stays empty.
	light := vmath.ortho_reverse_z(-1, 1, -1, 1, 2, 4)
	mesh := make_triangle_mesh(-4)
	defer assets.mesh_destroy(&mesh)

	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	testing.expect(t, shadow_map(&shadow, light, &mesh, &prepared), "shadow pass ok")
	for value in shadow.depth {
		testing.expect_value(t, value, f32(0))
	}
}
