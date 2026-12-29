package shade

import "src:texture"

// Texture lookups of one quad. Material textures usually share size and
// coordinates, hence the cache.
@(private)
Quad_Textures :: struct {
	uvs:         [2][2][4]f32, // u and v of each texture coordinate set
	derivatives: [2]texture.Quad_Derivatives, // by coordinate set
	mixed:       ^[2]texture.Lane_Derivatives, // as in Shading_Quad
	footprints:  texture.Footprint_Cache,
}
