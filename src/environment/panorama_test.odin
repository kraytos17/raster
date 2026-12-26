package environment

import "core:math"
import "core:slice"
import "core:testing"
import "src:asset"
import "src:vmath"

@(private = "file")
HEADER :: "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 8\n"

@(private = "file")
hdr_bytes :: proc(header: string, body: ..byte) -> []byte {
	data: [dynamic]byte
	append(&data, header)
	append(&data, ..body)
	return data[:]
}

@(test)
test_hdr_runs_and_literals_decode :: proc(t: ^testing.T) {
	// Red: a run of eight 128s. Green: eight literals. Blue: a run of zeros.
	// Exponent 129 scales a mantissa of 128 to 1.
	data := hdr_bytes(
		HEADER,
		2,
		2,
		0,
		8,
		136,
		128,
		8,
		0,
		16,
		32,
		48,
		64,
		80,
		96,
		112,
		136,
		0,
		136,
		129,
	)
	defer delete(data)

	pixels, width, height, err := load_hdr(data)
	defer delete(pixels)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect_value(t, [2]int{width, height}, [2]int{8, 1})
	for pixel, x in pixels {
		testing.expect_value(t, pixel, [3]f32{1, f32(x) / 8, 0})
	}
}

// Narrow rows are stored flat, top row first; exponent 0 is black.
@(test)
test_hdr_flat_rows_decode :: proc(t: ^testing.T) {
	data := hdr_bytes("#?RGBE\nEXPOSURE=1\r\n\n-Y 2 +X 1\n", 128, 64, 32, 130, 200, 200, 200, 0)
	defer delete(data)
	pixels, width, height, err := load_hdr(data)
	defer delete(pixels)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect_value(t, [2]int{width, height}, [2]int{1, 2})
	testing.expect(t, slice.equal(pixels, [][3]f32{{2, 1, 0.5}, {0, 0, 0}}), "pixels")
}

@(test)
test_hdr_rejects_bad_files :: proc(t: ^testing.T) {
	cases := []struct {
		header: string,
		body:   []byte,
		want:   asset.Error,
	} {
		{"", nil, .MalformedImage},
		{"#?NOPE\n\n-Y 1 +X 1\n", {1, 2, 3, 4}, .MalformedImage},
		{"#?RADIANCE\n", nil, .MalformedImage},
		{"#?RADIANCE\nFORMAT=32-bit_rle_xyze\n\n-Y 1 +X 1\n", {1, 2, 3, 4}, .UnsupportedFormat},
		{"#?RADIANCE\n\n-Y 1\n", nil, .MalformedImage},
		{"#?RADIANCE\n\n+Y 1 +X 1\n", {1, 2, 3, 4}, .UnsupportedFormat},
		{"#?RADIANCE\n\n-Y 1 -X 1\n", {1, 2, 3, 4}, .UnsupportedFormat},
		{"#?RADIANCE\n\n-Y 0 +X 1\n", nil, .MalformedImage},
		{"#?RADIANCE\n\n-Y 1 +X -1\n", nil, .MalformedImage},
		{"#?RADIANCE\n\n-Y x +X 1\n", nil, .MalformedImage},
		{"#?RADIANCE\n\n-Y 1 +X 8193\n", nil, .UnsupportedFormat},
		{"#?RADIANCE\n\n-Y 4097 +X 1\n", nil, .UnsupportedFormat},
		// Flat row one byte short.
		{"#?RADIANCE\n\n-Y 1 +X 2\n", {1, 2, 3, 4, 5, 6, 7}, .MalformedImage},
		// Encoded rows: cut off, empty count, run and literals past the row.
		{HEADER, {2, 2, 0, 8}, .MalformedImage},
		{HEADER, {2, 2, 0, 8, 0, 1}, .MalformedImage},
		// An empty count is not skipped, even with a whole row after it.
		{HEADER, {2, 2, 0, 8, 0, 136, 1, 136, 1, 136, 1, 136, 129}, .MalformedImage},
		{HEADER, {2, 2, 0, 8, 128 + 9, 1}, .MalformedImage},
		{HEADER, {2, 2, 0, 8, 9, 1, 2, 3, 4, 5, 6, 7, 8, 9}, .MalformedImage},
		{HEADER, {2, 2, 0, 8, 8, 1, 2}, .MalformedImage},
		{HEADER, {2, 2, 0, 8, 136, 1, 136, 1, 136, 1}, .MalformedImage},
	}
	for c in cases {
		data := hdr_bytes(c.header, ..c.body)
		defer delete(data)
		pixels, _, _, err := load_hdr(data)
		testing.expectf(t, err == c.want, "%q %v: %v", c.header, c.body, err)
		testing.expect(t, pixels == nil, "no pixels on failure")
		delete(pixels)
	}
}

PANORAMA_WIDTH :: 128
PANORAMA_HEIGHT :: 64

// A grey surrounding lights every surface with its own grey, scaled to the
// exposed mean times the exposure, and has no sun.
@(test)
test_grey_panorama_lights_evenly :: proc(t: ^testing.T) {
	pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
	defer delete(pixels)
	slice.fill(pixels, [3]f32{2, 2, 2})

	grey, _, has_sun, err := from_panorama(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 2)
	defer destroy_ibl(&grey)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, !has_sun, "no sun in a grey sky")
	for direction in ([3][2]f32{{0.5, 0.5}, {0.1, 0.9}, {0.7, 0.2}}) {
		for lookup in ([]struct {
				map_: ^Map,
				lod:  f32,
			}{{&grey.irradiance, 0}, {&grey.specular, 0}, {&grey.specular, 7}, {&grey.backdrop, 0}}) {
			got := sample(lookup.map_, direction.x, direction.y, lookup.lod)
			testing.expectf(t, abs(got.x - 0.7) < 0.01, "%v at %v: %v", lookup.lod, direction, got)
		}
	}
}

// The middle column looks along -Z, the right half turns toward +X and the top
// row is up. A bright patch is found where it is, lights with a bounded value
// and is seen at full brightness.
@(test)
test_panorama_orientation_and_sun :: proc(t: ^testing.T) {
	pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
	defer delete(pixels)
	for &p, i in pixels {
		x, y := i % PANORAMA_WIDTH, i / PANORAMA_WIDTH
		p = {0, 2, 0} if y < 12 else ({2, 0, 0} if x >= PANORAMA_WIDTH / 2 else {0, 0, 2})
	}
	// Right of the middle and above the horizon: ahead (-Z), turned toward +X, up.
	for y in 14 ..< 18 {
		for x in 78 ..< 82 {
			pixels[y * PANORAMA_WIDTH + x] = 5000
		}
	}

	env, sun, has_sun, err := from_panorama(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
	defer destroy_ibl(&env)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, has_sun, "the patch is a sun")
	azimuth := (f32(80) / PANORAMA_WIDTH - 0.5) * math.TAU
	elevation := math.PI / 2 - f32(16) / PANORAMA_HEIGHT * math.PI
	expected := vmath.Vec3 {
		math.cos(elevation) * math.sin(azimuth),
		math.sin(elevation),
		-math.cos(elevation) * math.cos(azimuth),
	}
	testing.expectf(t, vmath.dot(sun, expected) > 0.995, "sun %v, expected %v", sun, expected)

	look :: proc(environment: ^Map, direction: vmath.Vec3) -> vmath.Vec3 {
		u, v := octahedral_uv({f64(direction.x), f64(direction.y), f64(direction.z)})
		return sample(environment, f32(u), f32(v), 0)
	}
	sides := []struct {
		direction: vmath.Vec3,
		channel:   int,
	}{{{1, 0, 0}, 0}, {{-1, 0, 0}, 2}, {{0, 1, 0}, 1}}
	for side in sides {
		// Not the irradiance: the sun dominates it on the sides it lights.
		for surroundings in ([]^Map{&env.backdrop, &env.specular}) {
			got := look(surroundings, side.direction)
			strongest := max(got.x, got.y, got.z)
			testing.expectf(t, got[side.channel] == strongest, "%v: %v", side.direction, got)
		}
	}

	seen, lighting := look(&env.backdrop, expected).x, look(&env.specular, expected).x
	testing.expectf(t, seen > 100, "seen %v", seen)
	testing.expectf(t, lighting > 8 && lighting <= 16, "lighting %v", lighting)
}
