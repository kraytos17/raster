package backdrop

// The scenery behind a model: a studio or sky backdrop and a floor that catches
// its shadow. Drawn into the HDR plane before the geometry, so blended and
// transmissive surfaces composite over it.

import "core:math"
import environments "src:environment"
import "src:framebuffer"
import shadows "src:shadow"
import "src:vmath"

Style :: enum {
	Studio,
	Sky, // the lighting environment, softened
	Night,
}

Scenery :: struct {
	style:       Style,
	environment: ^environments.Ibl, // nil falls back to Studio
	ground:      ^Ground, // nil = no floor
	sun_toward:  vmath.Vec3,
	// Height over the floor that a panorama counts as taken from, right over the model,
	// in radii of the model. 0 if it only shows a sky, which then gets a plain ground.
	vantage:     f32,
	shade:       vmath.Vec3, // the part of the floor's display value its shadow takes
}

// The shade that suits the studio.
STUDIO_SHADE :: vmath.Vec3{0.45, 0.45, 0.45}

// The shade on level ground that gets `radiance` from a directional light, and the
// rest of its light from the surroundings.
sun_shade :: proc(
	radiance, toward: vmath.Vec3,
	environment: ^environments.Ibl,
) -> (
	shade: vmath.Vec3,
) {
	up := vmath.octahedral_encode({0, 1, 0})
	sky := environments.sample(&environment.irradiance, up.x, up.y, 0)
	for c in 0 ..< 3 {
		direct := radiance[c] * max(toward.y, 0) / math.PI
		if direct > 0 {
			shade[c] = 1 - math.pow(sky[c] / (sky[c] + direct), 1 / 2.2)
		}
	}
	return shade
}

// What is drawn behind the model, resolved once a view.
@(private)
Kind :: enum u8 {
	Studio,
	Night,
	Sky_Map, // the lighting environment, softened
	Panorama, // a photographed one, floor included
}

@(private)
kind_of :: proc(scenery: Scenery) -> Kind {
	switch scenery.style {
	case .Studio:
		return .Studio
	case .Night:
		return .Night
	case .Sky:
		if environment := scenery.environment; environment != nil {
			return .Panorama if len(environment.backdrop.texels) > 0 else .Sky_Map
		}
	}
	return .Studio
}

@(private)
BAND_ROWS :: 8

// The scenery is smooth, so it is worked out at every second pixel of each axis
// and interpolated between.
@(private)
SPACING :: 2

@(private)
POINTS :: 8

// Pixels that POINTS points span; the last point is the next run's first.
@(private)
RUN :: (POINTS - 1) * SPACING

@(private)
Backdrop_Ctx :: struct {
	fb:                 ^framebuffer.Framebuffer,
	backdrop:           Scenery,
	shadow:             ^shadows.Soft, // nil = no cast shadow
	eye:                vmath.Vec3,
	forward, right, up: vmath.Vec3, // right and up span the view plane at depth 1
	floor:              f32, // how much of the floor shows, 0 to 1
	tint:               vmath.Vec3, // the floor's display colour
	plain:              vmath.Vec3, // the light off the ground under a mere sky
	horizon:            [HORIZON]vmath.Vec3, // the light all round that it fades into
	kind:               Kind,
	jitter:             [2]f32, // the camera's, in pixels
	behind:             bool, // only where the depth plane shows nothing
}
