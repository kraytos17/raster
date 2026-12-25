package camera

import "core:math"
import "src:vmath"

// Head-on camera that fits the bounds, with margin, at the given aspect.
framed :: proc(mins, maxs: vmath.Vec3, aspect: f32) -> Camera {
	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(DEFAULT_FOV_Y / 2))
	tan_half_x := tan_half_y * aspect
	xs := [2]f32{mins.x, maxs.x}
	ys := [2]f32{mins.y, maxs.y}
	zs := [2]f32{mins.z, maxs.z}
	dist: f32 = 0.01
	for corner_x in xs {
		for corner_y in ys {
			for corner_z in zs {
				dx := abs(corner_x - center.x)
				dy := abs(corner_y - center.y)
				dz := corner_z - center.z
				need := max(dz + dx / (0.85 * tan_half_x), dz + dy / (0.85 * tan_half_y))
				dist = max(dist, need)
			}
		}
	}
	return {position = {center.x, center.y, center.z + dist}, focus = center, has_focus = true}
}
