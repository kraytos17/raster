package tiled

import "core:math/rand"
import "core:slice"
import "core:testing"
import "src:framebuffer"
import "src:pbr"
import "src:raster"
import "src:shade"
import "src:texture"

// A tile of small triangles with a soft gradient, whose texture is noise in its
// last four columns: the noise must keep every pixel, the rest must stay close.
@(test)
test_coarse_shading_keeps_detail_and_follows_gradients :: proc(t: ^testing.T) {
	SIZE :: RASTER_TILE_SIZE
	NOISE :: 12 // first column of noise
	state := rand.create(3)
	context.random_generator = rand.default_random_generator(&state)
	texels: [SIZE * SIZE]u32
	for &texel, i in texels {
		gray := rand.uint32() % 256 if i % SIZE >= NOISE else 200
		texel = 0xFF000000 | gray << 16 | gray << 8 | gray
	}
	tex, tex_err := texture.init(SIZE, SIZE, texels[:], .Tiled_4x4, .Srgb)
	testing.expect_value(t, tex_err, texture.Error.None)
	defer texture.destroy(&tex)
	shaders := [1]shade.Shader {
		{textures = #partial {.Base_Color = &tex}, eye_position = {0, 0, 4}, ambient = 1, material = pbr.material_default()},
	}

	triangles: [dynamic]shade.Prepared_Triangle
	defer delete(triangles)
	CELL :: 4
	for y := f32(0); y < SIZE; y += CELL {
		for x := f32(0); x < SIZE; x += CELL {
			a, b := [2]f32{x, y}, [2]f32{x + CELL, y}
			c, d := [2]f32{x, y + CELL}, [2]f32{x + CELL, y + CELL}
			for corners in ([2][3][2]f32{{a, b, c}, {b, d, c}}) {
				append(&triangles, gradient_triangle(t, corners, SIZE))
			}
		}
	}

	pending := pending_triangles(triangles[:])
	defer delete(pending)
	source := Triangle_Source {
		shaders = shaders[:],
		clipped = {triangles},
	}
	region := raster.Raster_Region{0, 0, SIZE, SIZE}
	full, full_err := framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, full_err, framebuffer.Error.None)
	defer framebuffer.destroy(&full)
	coarse, coarse_err := framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, coarse_err, framebuffer.Error.None)
	defer framebuffer.destroy(&coarse)
	for shading in shade.Shading {
		for fb in ([]^framebuffer.Framebuffer{&full, &coarse}) {
			slice.fill(fb.depth, 0)
			slice.fill(fb.hdr, 0)
			buffer := &deferred_buffer
			for &tri in pending {
				rasterize_prepared_deferred(fb, &source, &tri, region, nil, buffer)
			}
			shade_deferred_tile(fb, &source, region, buffer, shading, 0.1 if fb == &coarse else 0)
		}

		changed := 0
		for pixel, i in full.hdr {
			for c in 0 ..< 3 {
				value, got := pixel[c], coarse.hdr[i][c]
				if i % SIZE >= NOISE {
					testing.expectf(
						t,
						got == value,
						"%v: noise at %d: %v, not %v",
						shading,
						i * 3 + c,
						got,
						value,
					)
				} else {
					testing.expectf(
						t,
						value > 0 && abs(got - value) < 0.05 * value,
						"%v: gradient at %d: %v, not %v",
						shading,
						i * 3 + c,
						got,
						value,
					)
				}
				changed += int(got != value)
			}
		}
		testing.expect(t, changed > 0, "nothing was shaded coarsely")
	}
}

@(private = "file")
gradient_triangle :: proc(
	t: ^testing.T,
	corners: [3][2]f32,
	size: f32,
) -> (
	tri: shade.Prepared_Triangle,
) {
	points: [3]raster.Screen_Point
	corners := corners
	build :: proc(
		tri: ^shade.Prepared_Triangle,
		points: ^[3]raster.Screen_Point,
		corners: [3][2]f32,
		size: f32,
	) -> raster.Setup_Error {
		for corner, i in corners {
			points[i] = {corner.x, corner.y}
			vertex := &tri.vertices[i]
			vertex.attrs[shade.ATTR_UV] = corner.x / size
			vertex.attrs[shade.ATTR_UV + 1] = corner.y / size
			vertex.attrs[shade.ATTR_NORMAL + 2] = 1
			for channel in 0 ..< 3 {
				vertex.attrs[shade.ATTR_COLOR + channel] = 0.5 + 0.2 * (corner.x + corner.y) / size
			}
			vertex.attrs[shade.ATTR_COLOR + 3] = 1
		}
		err: raster.Setup_Error
		tri.setup, err = raster.make_screen_triangle(points^, {1, 1, 1}, {0.5, 0.5, 0.5})
		return err
	}

	err := build(&tri, &points, corners, size)
	if err == .Backfacing {
		slice.swap(corners[:], 1, 2)
		err = build(&tri, &points, corners, size)
	}
	testing.expect_value(t, err, raster.Setup_Error.None)
	return tri
}
