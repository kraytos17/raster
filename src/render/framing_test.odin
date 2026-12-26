package render

import "core:testing"
import "src:camera"
import "src:framebuffer"
import "src:gltf"
import meshes "src:mesh"
import "src:tiled"
import "src:vmath"

// Every corner of the framed bounds lands on screen, and not in a small corner
// of it.
@(private = "file")
expect_framed :: proc(
	t: ^testing.T,
	cam: camera.Camera,
	mins, maxs: vmath.Vec3,
	aspect: f32,
	loc := #caller_location,
) {
	fb, err := framebuffer.init(int(100 * aspect), 100)
	testing.expect_value(t, err, framebuffer.Error.None, loc = loc)
	defer framebuffer.destroy(&fb)
	textures: tiled.Pbr_Scene_Textures
	state, ok := tiled.pbr_draw_state(&fb, &textures, {}, cam, .Diffuse, false)
	testing.expect(t, ok, "camera", loc = loc)

	reach: f32
	for corner in 0 ..< 8 {
		point := vmath.Vec4 {
			corner & 1 != 0 ? maxs.x : mins.x,
			corner & 2 != 0 ? maxs.y : mins.y,
			corner & 4 != 0 ? maxs.z : mins.z,
			1,
		}
		clip := vmath.mul(state.shader.model_view_projection, point)
		ndc := clip.xyz / clip.w
		testing.expectf(
			t,
			clip.w > 0 && abs(ndc.x) <= 1 && abs(ndc.y) <= 1,
			"aspect %v: corner %v at %v",
			aspect,
			point.xyz,
			ndc,
			loc = loc,
		)
		reach = max(reach, abs(ndc.x), abs(ndc.y))
	}
	testing.expectf(t, reach > 0.6, "aspect %v: scene only reaches %v", aspect, reach, loc = loc)
}

@(test)
test_framing_fits_the_whole_scene_on_screen :: proc(t: ^testing.T) {
	left := make_test_triangle({0, 0, 1})
	right := make_test_triangle({0, 0, 1})
	for &position in left.positions {
		position += {-9, 2, -3}
	}
	for &position in right.positions {
		position += {7, -1, 4}
	}
	submeshes: [dynamic]gltf.Submesh
	append(&submeshes, gltf.Submesh{mesh = left}, gltf.Submesh{mesh = right})
	defer {
		meshes.destroy(&left)
		meshes.destroy(&right)
		delete(submeshes)
	}

	for aspect in ([]f32{0.5, 1, 2}) {
		expect_framed(t, frame_mesh(&left, aspect), {-10, 1, -3}, {-8, 3, -3}, aspect)
		expect_framed(t, frame_gltf(&submeshes, aspect), {-10, -2, -3}, {8, 3, 4}, aspect)
	}
}
