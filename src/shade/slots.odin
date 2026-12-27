package shade

import "src:pbr"
import "src:texture"
import "src:vmath"

// Texture lookups of one quad. Material textures usually share size and
// coordinates, hence the cache.
@(private)
Quad_Textures :: struct {
	uvs:         [2][2][4]f32, // u and v of each texture coordinate set
	derivatives: [2]texture.Quad_Derivatives, // by coordinate set
	mixed:       ^[2]texture.Lane_Derivatives, // as in Shading_Quad
	footprints:  texture.Footprint_Cache,
}

// Samples one material texture, or returns `fallback` when the slot is empty.
// Inlined, so an empty slot costs only the check: most materials bind few.
@(private)
sample_slot_quad :: #force_inline proc(
	textures: ^Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
	fallback: [4]vmath.Vec3,
) -> [4]vmath.Vec3 {
	if tex == nil {
		return fallback
	}

	set := 1 if texcoord == 1 else 0
	uv := textures.uvs[set]
	return sample_bound_rgb(
		tex,
		uv[0],
		uv[1],
		transform^,
		textures.derivatives[set],
		&textures.footprints,
	)
}

@(private = "file")
sample_bound_rgb :: #force_no_inline proc(
	tex: ^texture.Texture,
	u, v: [4]f32,
	transform: pbr.Uv_Transform,
	derivatives: texture.Quad_Derivatives,
	cache: ^texture.Footprint_Cache,
) -> [4]vmath.Vec3 {
	su, sv := u, v
	apply_uv_transform(&su, &sv, transform)
	return texture.sample_trilinear_rgb_quad4(
		tex,
		su,
		sv,
		transform_derivatives(derivatives, transform),
		cache,
	)
}

@(private)
sample_slot_packed :: #force_inline proc(
	textures: ^Quad_Textures,
	tex: ^texture.Texture,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
	fallback: [4]u32,
) -> [4]u32 {
	if tex == nil {
		return fallback
	}

	set := 1 if texcoord == 1 else 0
	uv := textures.uvs[set]
	apply_uv_transform(&uv[0], &uv[1], transform^)
	return texture.sample_trilinear_quad4(
		tex,
		uv[0],
		uv[1],
		transform_derivatives(textures.derivatives[set], transform^),
		&textures.footprints,
	)
}
