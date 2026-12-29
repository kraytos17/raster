package tiled

import "core:slice"
import "core:testing"
import "src:gltf"
import meshes "src:mesh"
import "src:pbr"
import shadows "src:shadow"
import "src:texture"
import "src:vmath"

@(private = "file")
cutout_submesh :: proc(mode: pbr.Alpha_Mode, alpha: f32) -> gltf.Submesh {
	sub: gltf.Submesh
	append(
		&sub.mesh.positions,
		vmath.Vec3{-0.8, -0.8, 0},
		vmath.Vec3{0.8, -0.8, 0},
		vmath.Vec3{0, 0.8, 0},
	)
	append(&sub.mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&sub.mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0.5, 1})
	append(&sub.mesh.indices, 0, 1, 2)
	sub.material.factors = pbr.material_default()
	sub.material.factors.alpha_mode = mode
	sub.material.factors.alpha = alpha
	return sub
}

// Texels the hard and soft shadow maps cover for one submesh.
@(private = "file")
shadow_coverage :: proc(t: ^testing.T, state: ^State, sub: gltf.Submesh) -> [2]int {
	submeshes := make([dynamic]gltf.Submesh, context.temp_allocator)
	append(&submeshes, sub)
	covered :: proc(depth: []f32) -> (count: int) {
		for value in depth {
			count += int(value != 0)
		}
		return
	}

	testing.expect(
		t,
		shadow_map_draws(state, shadows.light_view_projection(), submesh_casters(&submeshes)),
		"hard shadow map",
	)
	hard := covered(state.shadow_map.depth)
	testing.expect(t, soft_shadow_map(state, {}, submesh_casters(&submeshes)), "soft shadow map")
	return {hard, covered(state.soft_shadow.depth)}
}

// Cut-outs and see-through blended surfaces leave holes in their shadows.
@(test)
test_shadows_follow_alpha :: proc(t: ^testing.T) {
	// Transparent on the left, solid on the right.
	halves, halves_err := texture.init(2, 1, []u32{0x00FFFFFF, 0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, halves_err, texture.Error.None)
	defer texture.destroy(&halves)

	for workers in ([]int{1, 4}) {
		state: State
		testing.expect(t, state_init(&state, workers), "state init")
		defer state_destroy(&state)

		opaque := cutout_submesh(.Opaque, 1)
		defer meshes.destroy(&opaque.mesh)
		full := shadow_coverage(t, &state, opaque)
		full_depth := slice.clone(state.soft_shadow.depth, context.temp_allocator)
		testing.expect(t, full.x > 0 && full.y > 0, "opaque casts")

		for mode in ([]pbr.Alpha_Mode{.Mask, .Blend}) {
			textured := cutout_submesh(mode, 1)
			defer meshes.destroy(&textured.mesh)
			textured.material.textures[.Base_Color] = halves
			textured.material.present += {.Base_Color}
			part := shadow_coverage(t, &state, textured)
			for map_index in 0 ..< 2 {
				testing.expectf(
					t,
					part[map_index] > full[map_index] / 5 &&
					part[map_index] < full[map_index] * 4 / 5,
					"%v: %d of %d texels",
					mode,
					part[map_index],
					full[map_index],
				)
			}
			deeper := 0
			for value, i in state.soft_shadow.depth {
				deeper += int(value != 0 && value != full_depth[i])
			}
			testing.expect_value(t, deeper, 0)

			faint := cutout_submesh(mode, 0.25)
			defer meshes.destroy(&faint.mesh)
			testing.expect_value(t, shadow_coverage(t, &state, faint), [2]int{})
			solid := cutout_submesh(mode, 0.75)
			defer meshes.destroy(&solid.mesh)
			testing.expect_value(t, shadow_coverage(t, &state, solid), full)
		}
	}
}
