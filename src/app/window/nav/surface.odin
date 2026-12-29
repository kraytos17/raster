package nav

// Finding the point of the model under the pointer, to orbit around it.

import "core:math"
import cameras "src:camera"
import "src:gltf"
import "src:vmath"

// The nearest surface along the pixel at `at`, from (0, 0) in the top left corner of the
// view to (1, 1). `depth` is how far ahead of the camera it is. Goes over every triangle,
// as it is posed now.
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
