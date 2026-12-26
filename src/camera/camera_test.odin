package camera

import "core:math"
import "core:testing"
import "src:vmath"

@(test)
test_movement_speed_follows_the_distance_to_the_subject :: proc(t: ^testing.T) {
	cases := []struct {
		position, focus: vmath.Vec3,
		has_focus:       bool,
		want:            f32,
	} {


		// Focused: a share of the distance to the focus at any scale.
		{{0, 0, 0.1}, {}, true, 0.08},
		{{0, 3, 2}, {0, 3, 0}, true, 1.6},
		{{0, 0, 100}, {}, true, 80},
		// Unfocused: from the origin, within 2.5..20.
		{{0, 0, 3.5}, {9, 9, 9}, false, 2.8},
		{{0, 0, 0.1}, {}, false, 2.5},
		{{0, 0, 100}, {}, false, 20},
	}
	for c in cases {
		got := movement_speed({position = c.position, focus = c.focus, has_focus = c.has_focus})
		testing.expectf(t, abs(got - c.want) < 1e-5, "%v: %v", c, got)
	}
}

@(test)
test_from_forward_round_trips_through_direction :: proc(t: ^testing.T) {
	cam := from_forward({0, 0, 5}, {0, 0, -1}, 0.5, 0.1, 50)
	testing.expect_value(t, cam.yaw, f32(0))
	testing.expect_value(t, cam.pitch, f32(0))
	testing.expect_value(t, cam.focus, vmath.Vec3{0, 0, 4})
	testing.expect(t, cam.has_focus, "authored camera has focus")
	testing.expect_value(t, [3]f32{cam.fov_y, cam.near_plane, cam.far_plane}, [3]f32{0.5, 0.1, 50})

	forwards := []vmath.Vec3{{-1, 0, 0}, {1, 0, 0}, {0, 0, 1}, {0, 1, 0}, {0, -1, 0}, {2, -3, 6}}
	for f in forwards {
		forward := vmath.normalize(f)
		got, _ := direction(from_forward({}, forward, 1, 0.1, 10))
		testing.expectf(t, vmath.length(got - forward) < 1e-6, "%v came back %v", forward, got)
	}
	// Rounding can leave a unit vector a hair over 1 long.
	over := from_forward({}, {0, 1.0000001, 0}, 1, 0.1, 10)
	testing.expect(t, abs(over.pitch - math.PI / 2) < 1e-6, "clamped asin")
}

// Tipping the view over the top or under the bottom never jumps: forward and up
// stay perpendicular unit vectors that move no faster than the angle does.
@(test)
test_view_basis_is_continuous_through_every_pitch :: proc(t: ^testing.T) {
	STEP :: 0.005
	for yaw in ([]f32{0, 0.7, 2.5, -1.9}) {
		_, previous := direction({yaw = yaw, pitch = -math.TAU})
		for pitch := f32(-math.TAU); pitch <= math.TAU; pitch += STEP {
			forward, up := direction({yaw = yaw, pitch = pitch})
			testing.expect(t, abs(vmath.dot(forward, up)) < 1e-5, "perpendicular")
			testing.expect(t, abs(vmath.length(up) - 1) < 1e-5, "unit up")
			jump := vmath.length(up - previous)
			testing.expectf(t, jump < 1.5 * STEP, "yaw %v pitch %v: jumps %v", yaw, pitch, jump)
			previous = up
		}
	}
}

// Every corner is inside 85% of the view, and the camera is no farther than the
// tightest corner needs.
@(test)
test_framed_camera_fits_the_bounds :: proc(t: ^testing.T) {
	boxes := [][2]vmath.Vec3 {
		{{-1, -1, -1}, {1, 1, 1}},
		{{2, 3, 4}, {10, 4, 5}}, // wide, off centre
		{{-0.01, -3, 0}, {0.01, 3, 0}}, // tall and flat
		{{0, 0, -5}, {0.1, 0.1, 5}}, // deep
	}
	half := math.tan(f32(DEFAULT_FOV_Y) / 2)
	for box in boxes {
		for aspect in ([]f32{0.5, 1, 2.4}) {
			cam := framed(box[0], box[1], aspect)
			center := (box[0] + box[1]) * 0.5
			testing.expect_value(t, cam.focus, center)
			testing.expect_value(t, cam.position.xy, center.xy)
			testing.expect(t, cam.has_focus, "framed cameras orbit their subject")
			fill: f32
			for i in 0 ..< 8 {
				corner := vmath.Vec3{box[i & 1].x, box[i >> 1 & 1].y, box[i >> 2 & 1].z}
				ahead := cam.position.z - corner.z
				testing.expectf(t, ahead > 0, "%v behind the eye", corner)
				x := abs(corner.x - cam.position.x) / (ahead * half * aspect)
				y := abs(corner.y - cam.position.y) / (ahead * half)
				fill = max(fill, x, y)
			}
			testing.expectf(t, abs(fill - 0.85) < 1e-4, "%v aspect %v: %v", box, aspect, fill)
		}
	}
	// A single point still keeps the eye off it.
	testing.expect_value(t, framed({1, 1, 1}, {1, 1, 1}, 1).position, vmath.Vec3{1, 1, 1.01})
}
