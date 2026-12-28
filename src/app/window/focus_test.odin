package window

import "core:testing"
import "src:gltf"
import "src:vmath"

// Squares of two units facing +Z at the given depths, each its own submesh.
@(private = "file")
squares :: proc(heights: []f32) -> []gltf.Submesh {
	context.allocator = context.temp_allocator
	submeshes := make([]gltf.Submesh, len(heights))
	for &sub, i in submeshes {
		z := heights[i]
		append(&sub.mesh.positions, vmath.Vec3{-1, -1, z}, vmath.Vec3{1, -1, z})
		append(&sub.mesh.positions, vmath.Vec3{1, 1, z}, vmath.Vec3{-1, 1, z})
		append(&sub.mesh.indices, 0, 1, 2, 0, 2, 3)
	}
	return submeshes
}

@(private = "file")
front_view :: proc() -> Orbit {
	pose := Orbit_Pose {
		distance = 5,
	}
	return {pose = pose, goal = pose, home = pose, radius = 2}
}

@(test)
test_the_nearest_front_is_found_under_the_pointer :: proc(t: ^testing.T) {
	submeshes := squares({0, 1, 2})
	camera := orbit_camera(front_view())
	point, depth, found := surface_at(submeshes, -1, camera, 1.5, {0.5, 0.5})
	testing.expect(t, found && abs(depth - 3) < 1e-5, "the front one")
	testing.expectf(t, vmath.length(point - {0, 0, 2}) < 1e-5, "%v", point)

	// Seen from behind they are only there with both sides.
	behind := camera
	behind.position, behind.yaw = {0, 0, -5}, 3.14159265
	_, _, found = surface_at(submeshes, -1, behind, 1.5, {0.5, 0.5})
	testing.expect(t, !found, "culled")
	submeshes[1].material.factors.double_sided = true
	point, _, found = surface_at(submeshes, -1, behind, 1.5, {0.5, 0.5})
	testing.expectf(t, found && abs(point.z - 1) < 1e-4, "%v", point)
	_, _, found = surface_at(submeshes, -1, camera, 1.5, {0.01, 0.01})
	testing.expect(t, !found, "beside them")
}

// Up on the screen is up in the scene, and the point ends up in the middle, as far away.
@(test)
test_focusing_brings_the_point_to_the_middle :: proc(t: ^testing.T) {
	submeshes := squares({0})
	orbit := front_view()
	at := [2]f32{0.6, 0.35}
	point, depth, found := surface_at(submeshes, -1, orbit_camera(orbit), 1.5, at)
	testing.expectf(t, found && point.x > 0.1 && point.y > 0.1, "right and up: %v", point)

	orbit_focus(&orbit, point, depth)
	orbit.pose = orbit.goal
	centred, same, _ := surface_at(submeshes, -1, orbit_camera(orbit), 1.5, {0.5, 0.5})
	testing.expectf(t, vmath.length(centred - point) < 1e-4, "%v, not %v", centred, point)
	testing.expect(t, abs(same - depth) < 1e-4, "as large as before")

	// From there it goes closer than the whole model allows, until the view is reset.
	orbit_zoom(&orbit, 100)
	testing.expect(t, orbit.goal.distance < 0.2, "close")
	orbit_unfocus(&orbit)
	testing.expect_value(t, orbit.goal, orbit.home)
	orbit_zoom(&orbit, 100)
	testing.expect(t, orbit.goal.distance > 0.4, "no longer")
}
