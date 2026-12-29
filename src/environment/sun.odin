package environment

import "src:vmath"

// The strongest light of a panorama, which is no longer part of its maps.
Sun :: struct {
	toward:    vmath.Vec3, // unit
	radiance:  vmath.Vec3, // of a directional light
	size:      f32, // radians from its middle to its edge
	// A lamp or window too large for a highlight: the reflections still show it.
	reflected: bool,
}

// The brightness of a linear colour.
luminance :: proc(c: [3]f32) -> f32 {
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
}
