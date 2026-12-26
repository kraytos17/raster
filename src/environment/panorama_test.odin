package environment

import "core:math"
import "core:testing"
import "src:asset"
import "src:vmath"

@(private = "file")
HEADER :: "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 8\n"

@(test)
test_hdr_runs_and_literals_decode :: proc(t: ^testing.T) {
	data: [dynamic]byte
	defer delete(data)
	append(&data, HEADER)
	append(&data, 2, 2, 0, 8)
	// Red: a run of eight 128s. Green: eight literals. Blue: a run of zeros.
	append(&data, 128 + 8, 128)
	append(&data, 8, 0, 16, 32, 48, 64, 80, 96, 112)
	append(&data, 128 + 8, 0)
	// Exponent 129 scales a mantissa of 128 to 1.
	append(&data, 128 + 8, 129)

	pixels, width, height, err := load_hdr(data[:])
	defer delete(pixels)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect_value(t, width, 8)
	testing.expect_value(t, height, 1)
	testing.expect_value(t, pixels[0], [3]f32{1, 0, 0})
	testing.expect_value(t, pixels[4], [3]f32{1, 0.5, 0})

	_, _, _, cut := load_hdr(data[:len(data) - 3])
	testing.expect_value(t, cut, asset.Error.MalformedImage)
	_, _, _, other := load_hdr(data[1:])
	testing.expect_value(t, other, asset.Error.MalformedImage)
}

// A grey surrounding lights every surface with its own grey, scaled to the
// exposed mean, and has no sun. A small bright patch is found where it is.
@(test)
test_panorama_lighting_and_sun :: proc(t: ^testing.T) {
	WIDTH :: 128
	HEIGHT :: 64
	pixels := make([][3]f32, WIDTH * HEIGHT)
	defer delete(pixels)
	for &p in pixels {
		p = 2
	}

	grey, _, grey_has_sun, err := from_panorama(pixels, WIDTH, HEIGHT, 1)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, !grey_has_sun, "no sun in a grey sky")
	for direction in ([3][2]f32{{0.5, 0.5}, {0.1, 0.9}, {0.7, 0.2}}) {
		irradiance := sample(&grey.irradiance, direction.x, direction.y, 0)
		rough := sample(&grey.specular, direction.x, direction.y, 7)
		testing.expectf(t, abs(irradiance.x - 0.35) < 0.01, "irradiance %v", irradiance)
		testing.expectf(t, abs(rough.x - 0.35) < 0.01, "rough specular %v", rough)
	}
	destroy_ibl(&grey)

	// Right of the middle and above the horizon: ahead (-Z), turned toward +X, up.
	for y in 14 ..< 18 {
		for x in 78 ..< 82 {
			pixels[y * WIDTH + x] = 5000
		}
	}
	lit, sun, has_sun, lit_err := from_panorama(pixels, WIDTH, HEIGHT, 1)
	defer destroy_ibl(&lit)
	testing.expect_value(t, lit_err, asset.Error.None)
	testing.expect(t, has_sun, "the patch is a sun")
	azimuth := (f32(80) / WIDTH - 0.5) * math.TAU
	elevation := math.PI / 2 - f32(16) / HEIGHT * math.PI
	expected := vmath.Vec3 {
		math.cos(elevation) * math.sin(azimuth),
		math.sin(elevation),
		-math.cos(elevation) * math.cos(azimuth),
	}
	testing.expectf(t, vmath.dot(sun, expected) > 0.995, "sun %v, expected %v", sun, expected)
}
