package gltf

import "core:mem"
import "core:testing"
import "src:asset"
import "src:vmath"

@(test)
test_sampler_segment :: proc(t: ^testing.T) {
	Case :: struct {
		times: []f32,
		time:  f32,
		index: int,
		alpha: f32,
	}
	keys := []f32{0, 1, 2, 4}
	cases := []Case {
		{nil, 1, 0, 0},
		{{2}, 99, 0, 0},
		{keys, -5, 0, 0},
		{keys, 0, 0, 0},
		{keys, 3, 2, 0.5},
		{keys, 4, 3, 0},
		{keys, 99, 3, 0},
		// A duplicated key time picks the later key.
		{{0, 1, 1, 2}, 1, 2, 0},
	}
	for c in cases {
		sampler := Sampler {
			times      = c.times,
			components = 1,
		}
		index, alpha := sampler_segment(&sampler, c.time)
		testing.expectf(
			t,
			index == c.index && alpha == c.alpha,
			"%v at %v: %d, %v",
			c.times,
			c.time,
			index,
			alpha,
		)
	}
}

@(test)
test_sample_linear_and_step :: proc(t: ^testing.T) {
	Case :: struct {
		interpolation: Anim_Interpolation,
		time:          f32,
		want:          [3]f32,
	}
	cases := []Case {
		{.Linear, 0.5, {0.5, 1, 1.5}},
		{.Linear, 5, {2, 4, 6}},
		{.Step, 1.9, {0, 0, 0}},
		{.Step, 2, {2, 4, 6}},
	}
	for c in cases {
		sampler := Sampler {
			times         = {0, 2},
			output        = {0, 0, 0, 2, 4, 6},
			components    = 3,
			interpolation = c.interpolation,
		}
		weights: [3]f32
		sample_all(&sampler, c.time, weights[:], sampler.components)
		testing.expectf(t, weights == c.want, "%v: %v", c, weights)
		testing.expectf(t, sample_vec(&sampler, c.time).xyz == c.want, "vec %v", c)
	}
}

// Node channels and morph weights sample cubic splines separately; both scale
// the tangents by the key spacing.
@(test)
test_sample_cubic_spline :: proc(t: ^testing.T) {
	sampler := Sampler {
		times         = {0, 2},
		// Per key: in-tangent, value, out-tangent. The outermost two are unused.
		output        = {100, 1, 8, 16, 3, 100},
		components    = 1,
		interpolation = .CubicSpline,
	}
	Case :: struct {
		time, want: f32,
	}
	for c in ([]Case{{-1, 1}, {0, 1}, {0.5, 2.0625}, {2, 3}, {5, 3}}) {
		weight: [1]f32
		sample_all(&sampler, c.time, weight[:], sampler.components)
		testing.expectf(t, weight[0] == c.want, "weight at %v: %v", c.time, weight[0])
		value := sample_vec(&sampler, c.time).x
		testing.expectf(t, value == c.want, "value at %v: %v", c.time, value)
	}
}

@(test)
test_sample_rotation :: proc(t: ^testing.T) {
	// Identity to a quarter turn about Z.
	quarter := []f32{0, 0, 0, 1, 0, 0, 0.7071068, 0.7071068}
	// The same rotation written with the opposite sign.
	negated := []f32{0, 0, 0, 1, 0, 0, -0.7071068, -0.7071068}
	// Zero tangents around a half turn: the raw midpoint is not unit length.
	cubic := []f32{0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0}
	Case :: struct {
		output:        []f32,
		interpolation: Anim_Interpolation,
		want:          vmath.Vec4,
	}
	cases := []Case {
		{quarter, .Linear, {0, 0, 0.3826834, 0.9238795}},
		{negated, .Linear, {0, 0, 0.3826834, 0.9238795}},
		{quarter, .Step, {0, 0, 0, 1}},
		{cubic, .CubicSpline, {0, 0, 0.7071068, 0.7071068}},
	}
	for c in cases {
		sampler := Sampler {
			times         = {0, 1},
			output        = c.output,
			components    = 4,
			interpolation = c.interpolation,
		}
		got := sample_rotation(&sampler, 0.5)
		delta := got - c.want
		testing.expectf(
			t,
			abs(delta.x) + abs(delta.y) + abs(delta.z) + abs(delta.w) < 1e-5,
			"%v: %v, want %v",
			c.interpolation,
			got,
			c.want,
		)
	}
	// Nearly parallel ends with opposite signs take the short way too.
	identity := vmath.Vec4{0, 0, 0, 1}
	testing.expect_value(t, slerp(identity, -identity, 0.5), identity)
}

@(test)
test_skinned_animation_poses :: proc(t: ^testing.T) {
	f := skin_geometry()
	submeshes, ok := load_ok(t, skinned_glb(&f, SLIDE_ANIMATION))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	// Loaded in the rest pose.
	expect_positions(t, sub.mesh.positions[:], {{10, 0, 5}, {6, 10, 5}, {0, 21, 5}}, "rest")
	testing.expect_value(t, sub.mesh.normals[1], vmath.Vec3{0, 0, 1})

	Case :: struct {
		time:      f32,
		joint_x:   f32,
		blended_x: f32,
	}
	// Two second loop: negative times and times past the end wrap.
	cases := []Case{{1, 15, 8.5}, {0, 10, 6}, {3, 15, 8.5}, {-0.5, 17.5, 9.75}, {2, 10, 6}}
	for c in cases {
		apply_animation(sub, c.time)
		expect_positions(
			t,
			sub.mesh.positions[:],
			{{c.joint_x, 0, 5}, {c.blended_x, 10, 5}, {0, 21, 5}},
			c.time,
		)
	}
}

@(test)
test_skinned_animation_cubic_spline :: proc(t: ^testing.T) {
	f := skin_geometry()
	// Keys 10 and 20 with zero tangents.
	output := add_accessor(
		&f,
		[]f32{0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 0, 0},
		"VEC3",
	)
	testing.expect_value(t, output, 8)
	animation := replaced(
		SLIDE_ANIMATION,
		`"output":7`,
		`"output":8,"interpolation":"CUBICSPLINE"`,
	)
	submeshes, ok := load_ok(t, skinned_glb(&f, animation))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	apply_animation(&submeshes[0], 0.5)
	// u = ¼: ease in, short of the linear 12.5.
	expect_positions(
		t,
		submeshes[0].mesh.positions[:],
		{{11.5625, 0, 5}, {6.78125, 10, 5}, {0, 21, 5}},
		"cubic",
	)
}

@(test)
test_animation_selection :: proc(t: ^testing.T) {
	f := skin_geometry()
	lift := add_accessor(&f, []f32{0, 20, 0, 0, 40, 0}, "VEC3")
	testing.expect_value(t, lift, 8)
	second := replaced(
		replaced(SLIDE_ANIMATION, `"output":7`, `"output":8`),
		`"node":1`,
		`"node":2`,
	)
	submeshes, ok := load_ok(t, skinned_glb(&f, cat(SLIDE_ANIMATION, ",", second)))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	slid := []vmath.Vec3{{15, 0, 5}, {8.5, 10, 5}, {0, 21, 5}}
	lifted := []vmath.Vec3{{10, 0, 5}, {6, 15, 5}, {0, 31, 5}}

	apply_animation(sub, 1, 0)
	expect_positions(t, sub.mesh.positions[:], slid, "first")
	apply_animation(sub, 1, 1)
	expect_positions(t, sub.mesh.positions[:], lifted, "second")
	// Out of range indices keep the current pose.
	for index in ([]int{-1, 2}) {
		apply_animation(sub, 0.25, index)
		expect_positions(t, sub.mesh.positions[:], lifted, index)
	}
}

// Submeshes of one skin share a rig, which is evaluated once per wrapped time.
@(test)
test_shared_rig_is_evaluated_once_per_time :: proc(t: ^testing.T) {
	f := skin_geometry()
	submeshes, ok := load_ok(t, skinned_glb(&f, SLIDE_ANIMATION))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	rig := sub.parts[0].rig

	apply_animation(sub, 1)
	apply_animation(sub, 3)
	testing.expect_value(t, rig.eval_count, 1)
	apply_animation(sub, 0.5)
	testing.expect_value(t, rig.eval_count, 2)
}

// Everything a load returns lives in the allocator it was given, whatever
// context.allocator is, including what rigs share.
@(test)
test_load_honors_its_allocator :: proc(t: ^testing.T) {
	f := skin_geometry()
	glb := skinned_glb(&f, SLIDE_ANIMATION)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	submeshes, err := parse(glb, ".", allocator)
	testing.expect_value(t, err, asset.Error.None)
	destroy(&submeshes, allocator)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
