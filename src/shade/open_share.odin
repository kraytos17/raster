package shade

import "core:simd"
import "src:openness"

// The part of the light around them that walls give back where they hide the rest.
@(private = "file")
WALL_LIGHT :: 0.5

// How much of the environment a reflection sees past the model, from 0 to 1.
// `geometric` is the normal before normal mapping, `reflection` a unit vector.
@(private)
open_share8 :: proc(
	volume: ^openness.Volume,
	position, geometric, reflection: Vec8x3,
) -> simd.f32x8 {
	normal := normalize3(geometric)
	// A cell off the surface, or half of what blends there lies behind it.
	away := simd.f32x8(volume.cell)
	open := openness.sample8(
		volume,
		{position.x + normal.x * away, position.y + normal.y * away, position.z + normal.z * away},
	)

	// A flat surface in the open sees half of all directions, and more of them the
	// closer to its normal. That has to come out as 1.
	facing := simd.max(dot8(reflection, normal), simd.f32x8(0))
	whole := simd.f32x8(0.5) + simd.f32x8(0.75) * facing
	toward := Vec8x3{open[1], open[2], open[3]}
	return sat8((open[0] + dot8(toward, reflection)) / whole)
}

// Reflected light of which only `share` gets past the model. The rest comes from its
// walls, lit about as much as this place.
@(private)
blocked :: #force_inline proc(light, irradiance, share: $T) -> T {
	return light * share + irradiance * (T(WALL_LIGHT) * (T(1) - share))
}
