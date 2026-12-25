package tiled

import "core:math/rand"
import "core:slice"
import "core:testing"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:raster"
import "src:render/floor"
import "src:vmath"

// Triangles down to a pixel in size, so that many quads show several of them.
// Uvs vary per triangle, which changes mip levels; every third triangle has
// none, so its quads merge with others like it.
@(private = "file")
random_triangles :: proc(count: int, width, height: f32) -> [dynamic]floor.Prepared_Triangle {
	sizes := [?]f32{1.5, 4, 12, 40}
	triangles: [dynamic]floor.Prepared_Triangle
	for i in 0 ..< count {
		tri: floor.Prepared_Triangle
		size := sizes[i % len(sizes)]
		center := [2]f32{rand.float32_range(0, width), rand.float32_range(0, height)}
		points: [3]raster.Screen_Point
		inv_w, z: [3]f32
		for &point, corner in points {
			point = {
				center.x + rand.float32_range(-size, size),
				center.y + rand.float32_range(-size, size),
			}
			// Some helper pixels fall behind the eye.
			inv_w[corner] = rand.float32_range(-0.2 if i % 5 == 0 else 0.2, 1)
			z[corner] = rand.float32()
			vertex := &tri.vertices[corner]
			for &attribute in vertex.attrs {
				attribute = rand.float32_range(-1, 1)
			}
			for color in floor.ATTR_COLOR ..< floor.ATTR_COLOR + 4 {
				vertex.attrs[color] = rand.float32()
			}
			if i % 3 == 0 {
				vertex.attrs[floor.ATTR_UV], vertex.attrs[floor.ATTR_UV + 1] = 0, 0
			}
		}
		err: raster.Setup_Error
		tri.setup, err = raster.make_screen_triangle(points, inv_w, z)
		if err == .Backfacing {
			slice.swap(points[:], 1, 2)
			tri.setup, err = raster.make_screen_triangle(points, inv_w, z)
		}
		if err == .None {
			append(&triangles, tri)
		}
	}
	return triangles
}

// Deferred shading must give exactly the pixels of forward shading, whatever
// mix of triangles ends up in a quad.
@(test)
test_deferred_tiles_match_forward_for_any_mix_of_triangles :: proc(t: ^testing.T) {
	WIDTH :: 40
	HEIGHT :: 26 // the last row of tiles is cut off
	state := rand.create(5)
	context.random_generator = rand.default_random_generator(&state)
	texels: [32 * 32]u32
	for &texel in texels {
		texel = rand.uint32()
	}
	tex, tex_err := texture.init(32, 32, texels[:], .Tiled_4x4, .Srgb)
	testing.expect_value(t, tex_err, texture.Error.None)
	defer texture.destroy(&tex)
	normal_map, normal_err := texture.init(32, 32, texels[:])
	testing.expect_value(t, normal_err, texture.Error.None)
	defer texture.destroy(&normal_map)
	shader := floor.Shader {
		texture       = &tex,
		normal_map    = &normal_map,
		eye_position  = {0, 0, 4},
		sun_direction = vmath.normalize(vmath.Vec3{1, 2, 3}),
		sun_radiance  = {2, 2, 2},
		sun_scale     = 0.6,
		ambient       = 0.4,
		material      = pbr.material_default(),
	}

	forward, forward_err := memory.framebuffer_init(WIDTH, HEIGHT)
	testing.expect_value(t, forward_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&forward)
	deferred, deferred_err := memory.framebuffer_init(WIDTH, HEIGHT)
	testing.expect_value(t, deferred_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&deferred)
	most_in_quad := 0
	for round in 0 ..< 40 {
		pbr_shading := round % 2 == 0
		// The scalar PBR path as well.
		shader.material.anisotropy = 0.5 if round % 4 == 0 else 0
		triangles := random_triangles(400, WIDTH, HEIGHT)
		defer delete(triangles)
		for fb in ([]^memory.Framebuffer{&forward, &deferred}) {
			slice.fill(fb.color, 0)
			slice.fill(fb.depth, 0)
		}
		for tile_y in 0 ..< 2 {
			for tile_x in 0 ..< 3 {
				region := raster.Raster_Region {
					min_x = tile_x * RASTER_TILE_SIZE,
					min_y = tile_y * RASTER_TILE_SIZE,
					max_x = min((tile_x + 1) * RASTER_TILE_SIZE, WIDTH),
					max_y = min((tile_y + 1) * RASTER_TILE_SIZE, HEIGHT),
				}
				buffer := &deferred_buffer
				for &tri in triangles {
					if pbr_shading {
						floor.rasterize_prepared_pbr(&forward, &shader, &tri, region)
					} else {
						floor.rasterize_prepared_diffuse(&forward, &shader, &tri, region)
					}
					rasterize_prepared_deferred(&deferred, &tri, region, nil, buffer)
				}
				for won in buffer.won {
					in_quad := 0
					for pixels in won {
						in_quad += 1 if pixels != 0 else 0
					}
					most_in_quad = max(most_in_quad, in_quad)
				}
				shade_deferred_tile(&deferred, &shader, region, buffer, pbr_shading)
			}
		}
		testing.expect(t, slice.equal(forward.depth, deferred.depth), "same depth")
		if !slice.equal(forward.color, deferred.color) {
			testing.expectf(t, false, "round %d: colors differ", round)
			return
		}
	}
	testing.expect_value(t, most_in_quad, 4)
}
