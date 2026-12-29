package tiled

import "core:math"
import "src:executor"
import "src:shadow"
import "src:vmath"

// Light view of a cube around every caster. The cube's size moves in steps of
// 2^(1/4) and its position in whole texels, so shadow edges of an animated
// model do not crawl as its bounds change.
soft_shadow_view :: proc(
	sun_direction: vmath.Vec3,
	casters: []Shadow_Caster,
) -> (
	view: vmath.Mat4,
	texel: f32,
) {
	up: vmath.Vec3 = {0, 0, 1} if abs(sun_direction.y) > 0.99 else {0, 1, 0}
	right := vmath.normalize(vmath.cross(up, sun_direction))
	top := vmath.cross(sun_direction, right)
	low: vmath.Vec3 = max(f32)
	high: vmath.Vec3 = min(f32)
	for caster in casters {
		for position in caster.mesh.positions {
			point := vmath.Vec3 {
				vmath.dot(right, position),
				vmath.dot(top, position),
				vmath.dot(sun_direction, position),
			}
			for axis in 0 ..< 3 {
				low[axis] = min(low[axis], point[axis])
				high[axis] = max(high[axis], point[axis])
			}
		}
	}

	extent := high - low
	// The margin keeps the filter inside the map at the outermost points.
	half := 0.5 * 1.03 * max(extent.x, extent.y, extent.z)
	if !(half > 0) {
		half = 1 // no casters, or a single point
	}

	half = math.pow(2, math.ceil(math.log2(half) * 4) / 4)
	texel = 2 * half / shadow.SOFT_SIZE
	center := (low + high) * 0.5
	for &coordinate in center {
		coordinate = math.round(coordinate / texel) * texel
	}

	target := right * center.x + top * center.y + sun_direction * center.z
	view = vmath.mul(
		vmath.ortho_reverse_z(-half, half, -half, half, half, 3 * half),
		vmath.look_at(target + sun_direction * (2 * half), target, up),
	)
	return view, texel
}

// Renders the casters into the state's soft shadow map. Until another shadow
// map is rendered, scene draws with shadows enabled filter this one.
// `sun_toward` zero means the default sun, as in scene_light_view_projection, and
// `sun_size` zero the default size.
soft_shadow_map :: proc(
	state: ^State,
	sun_toward: vmath.Vec3,
	casters: []Shadow_Caster,
	sun_size: f32 = 0,
) -> bool {
	sun: vmath.Vec3 = shadow.DEFAULT_SUN_TOWARD if sun_toward == {} else sun_toward
	soft := &state.soft_shadow
	soft.view, soft.texel = soft_shadow_view(vmath.normalize(sun), casters)
	soft.size = sun_size if sun_size > 0 else shadow.DEFAULT_SUN_SIZE
	state.use_soft_shadow = true
	shadow_pass(soft.depth, shadow.SOFT_SIZE, soft.view, casters, state) or_return
	executor.execute(shadow.Soft, &state.executor, shadow.SOFT_BLOCKS, soft, shadow.update_blocks)
	return true
}
