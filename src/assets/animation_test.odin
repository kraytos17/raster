package assets

import "core:math"
import "core:testing"
import "src:vmath"

@(test)
test_sampler_segment_edges :: proc(t: ^testing.T) {
	empty := Gltf_Sampler {
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha := gltf_sampler_segment(&empty, 1)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	single := Gltf_Sampler {
		times         = []f32{2},
		output        = []f32{1, 2, 3},
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha = gltf_sampler_segment(&single, 99)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	sampler := Gltf_Sampler {
		times         = []f32{0, 1, 2, 4},
		output        = []f32{0, 0, 0, 1, 1, 1, 2, 2, 2, 4, 4, 4},
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha = gltf_sampler_segment(&sampler, -5)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	index, alpha = gltf_sampler_segment(&sampler, 3)
	testing.expect_value(t, index, 2)
	testing.expect_value(t, alpha, f32(0.5))

	index, alpha = gltf_sampler_segment(&sampler, 4)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, alpha, f32(0))

	index, alpha = gltf_sampler_segment(&sampler, 99)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, alpha, f32(0))

	dup := Gltf_Sampler {
		times         = []f32{0, 1, 1, 2},
		output        = []f32{0, 1, 2, 3},
		components    = 1,
		interpolation = .Linear,
	}
	index, alpha = gltf_sampler_segment(&dup, 1)
	testing.expect_value(t, index, 2)
	testing.expect_value(t, alpha, f32(0))
}

@(test)
test_slerp_midpoint_and_sign_flip :: proc(t: ^testing.T) {
	a := vmath.Vec4{0, 0, 0, 1}
	testing.expect_value(t, gltf_slerp(a, a, 0.5), a)
	testing.expect_value(t, gltf_slerp(a, {0, 0, 0, -1}, 0.5), a)

	b := vmath.Vec4{0, 0, 0.7071068, 0.7071068}
	mid := gltf_slerp(a, b, 0.5)
	testing.expect(t, abs(mid.z - 0.3826834) < 1e-5, "slerp midpoint z is sin(pi/8)")
	testing.expect(t, abs(mid.w - 0.9238795) < 1e-5, "slerp midpoint w is cos(pi/8)")
}

@(test)
test_sample_all_linear_and_step :: proc(t: ^testing.T) {
	sampler := Gltf_Sampler {
		times         = []f32{0, 2},
		output        = []f32{0, 0, 0, 2, 4, 6},
		components    = 3,
		interpolation = .Linear,
	}
	out: [3]f32
	gltf_sample_all(&sampler, 1, out[:])
	testing.expect_value(t, out, [3]f32{1, 2, 3})

	sampler.interpolation = .Step
	gltf_sample_all(&sampler, 1.9, out[:])
	testing.expect_value(t, out, [3]f32{0, 0, 0})

	gltf_sample_all(&sampler, 2, out[:])
	testing.expect_value(t, out, [3]f32{2, 4, 6})
}

@(test)
test_sample_cubic_smoothstep_midpoint :: proc(t: ^testing.T) {
	sampler := Gltf_Sampler {
		times         = []f32{0, 1},
		// Per key: [inTangent, value, outTangent] with comps=1.
		output        = []f32{0, 0, 0, 0, 1, 0},
		components    = 1,
		interpolation = .CubicSpline,
	}
	testing.expect_value(t, gltf_sample_cubic(&sampler, 0).x, f32(0))
	mid := gltf_sample_cubic(&sampler, 0.5)
	testing.expect(t, abs(mid.x - 0.5) < 1e-6, "cubic midpoint is smoothstep(0.5)")
	testing.expect_value(t, gltf_sample_cubic(&sampler, 1).x, f32(1))
	testing.expect_value(t, gltf_sample_cubic(&sampler, 5).x, f32(1))
	testing.expect(
		t,
		!math.is_nan(mid.y) && !math.is_inf(mid.y) && !math.is_nan(mid.z) && !math.is_inf(mid.z),
		"untouched components stay default",
	)
}
