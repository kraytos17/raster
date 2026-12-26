package tiled

import "core:math"
import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:texture"
import "src:vmath"

// Shading smooth areas at a lower rate must not show: texture detail is shaded
// pixel by pixel, and flat colour comes out the same either way.
@(test)
test_coarse_shading_keeps_the_picture :: proc(t: ^testing.T) {
	SIZE :: 128
	mesh: meshes.Mesh
	defer meshes.destroy(&mesh)
	// One large triangle, so that most of the view is inside it.
	append(&mesh.positions, vmath.Vec3{-6, -3, 0}, vmath.Vec3{6, -3, 0}, vmath.Vec3{0, 7, 0})
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{6, 0}, vmath.Vec2{3, 5})
	append(&mesh.indices, 0, 1, 2)

	white, checker: [64 * 64]u32
	for &texel, i in white {
		texel = 0xFFFFFFFF
		checker[i] = 0xFFFFFFFF if (i % 64 / 8 + i / 64 / 8) % 2 == 0 else 0xFF202020
	}

	state: State
	testing.expect(t, state_init(&state, 2), "state init")
	defer state_destroy(&state)
	for texels in ([2][]u32{white[:], checker[:]}) {
		base, base_err := texture.init(64, 64, texels, .Tiled_4x4, .Srgb)
		testing.expect_value(t, base_err, texture.Error.None)
		defer texture.destroy(&base)

		frames: [2]framebuffer.Framebuffer
		defer for &fb in frames {
			framebuffer.destroy(&fb)
		}
		for &fb, coarse in frames {
			err: framebuffer.Error
			fb, err = framebuffer.init_ex(SIZE, SIZE, true)
			testing.expect_value(t, err, framebuffer.Error.None)
			state.use_coarse_shading = coarse == 1
			draws := [1]Draw {
				{mesh = &mesh, textures = {base = &base}, material = pbr.material_default()},
			}
			cam := camera.Camera {
				position = {0, 0, 3},
			}
			testing.expect(t, draw(&fb, draws[:], cam, &state, false, .Pbr, true), "draw")
		}

		worst: f32
		for value, i in frames[0].hdr {
			other := frames[1].hdr[i]
			seen := math.sqrt(value / (1 + value)) - math.sqrt(other / (1 + other))
			worst = max(worst, abs(seen))
		}
		testing.expectf(t, worst < 0.02, "coarse shading is off by %v (texel 9: %x)", worst, texels[8])
	}
}
