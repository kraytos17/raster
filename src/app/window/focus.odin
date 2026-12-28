package window

// Finding the point of the model under the pointer, to orbit around it.

import "core:math"
import cameras "src:camera"
import "src:gltf"
import "src:vmath"

// The nearest surface along the pixel at `at`, from (0, 0) in the top left corner of the
// view to (1, 1). `depth` is how far ahead of the camera it is. Goes over every triangle,
// as it is posed now.
@(private)
surface_at :: proc(
	submeshes: []gltf.Submesh,
	variant_index: int,
	camera: cameras.Camera,
	aspect: f32,
	at: [2]f32,
) -> (
	point: vmath.Vec3,
	depth: f32,
	found: bool,
) {
	forward, up := cameras.direction(camera)
	right := vmath.cross(forward, up)
	tan_y := math.tan(camera.fov_y / 2)
	// One unit along `ray` is one unit ahead, so distances along it are depths.
	ray := forward + right * ((2 * at.x - 1) * tan_y * aspect) + up * ((1 - 2 * at.y) * tan_y)
	depth = max(f32)
	for &sub in submeshes {
		material, shown := gltf.variant_material(&sub, variant_index)
		mesh := &sub.mesh
		if !shown || mesh.topology != .Triangles {
			continue
		}

		both_sides := material.factors.double_sided
		for i := 0; i + 2 < len(mesh.indices); i += 3 {
			a := mesh.positions[mesh.indices[i]]
			ab := mesh.positions[mesh.indices[i + 1]] - a
			ac := mesh.positions[mesh.indices[i + 2]] - a

			// Moeller and Trumbore. Positive for a triangle that faces the camera.
			across := vmath.cross(ray, ac)
			facing := vmath.dot(ab, across)
			if facing == 0 || facing < 0 && !both_sides {
				continue
			}

			from := camera.position - a
			u := vmath.dot(from, across) / facing
			if !(u >= 0 && u <= 1) {
				continue
			}

			along := vmath.cross(from, ab)
			v := vmath.dot(ray, along) / facing
			if !(v >= 0 && u + v <= 1) {
				continue
			}

			t := vmath.dot(ac, along) / facing
			if t > camera.near_plane && t < depth {
				depth, found = t, true
			}
		}
	}
	return camera.position + ray * depth if found else {}, depth, found
}

// Orbits around what is under the pointer from now on, or around the whole model again
// if that is nothing.
@(private)
focus_at :: proc(d: ^State, x, y: f32) {
	size := [2]f32{f32(d.fb.width), f32(d.fb.height)}
	if size.x <= 0 || size.y <= 0 {
		return
	}

	// The painter poses the meshes of an animated model.
	still(d)
	at := pointer_pixels(d, x, y) / size
	assets := &d.model.assets
	point, depth, found := surface_at(
		assets.submeshes[:],
		assets.variant_index,
		orbit_camera(d.orbit),
		size.x / size.y,
		at,
	)
	if found {
		orbit_focus(&d.orbit, point, depth)
		toast(d, "turning around this point, R for all of it")
	} else if d.orbit.focused {
		orbit_unfocus(&d.orbit)
		toast(d, "turning around the model")
	}
}
