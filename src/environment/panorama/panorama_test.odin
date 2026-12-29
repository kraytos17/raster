package panorama

import "base:runtime"
import "core:math"
import "core:slice"
import "core:testing"
import "src:asset"
import environments "src:environment"
import rgbe "src:environment/radiance"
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

	pixels, width, height, err := rgbe.load(data)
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
	pixels, width, height, err := rgbe.load(data)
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
		pixels, _, _, err := rgbe.load(data)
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

	grey, _, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 2)
	defer environments.destroy_ibl(&grey)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, !has_sun, "no sun in a grey sky")
	for direction in ([3][2]f32{{0.5, 0.5}, {0.1, 0.9}, {0.7, 0.2}}) {
		for lookup in ([]struct {
				map_: ^environments.Map,
				lod:  f32,
			}{{&grey.irradiance, 0}, {&grey.specular, 0}, {&grey.specular, 7}}) {
			got := environments.sample(lookup.map_, direction.x, direction.y, lookup.lod)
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

	env, sun, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
	defer environments.destroy_ibl(&env)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, has_sun, "the patch is a sun")
	azimuth := (f32(80) / PANORAMA_WIDTH - 0.5) * math.TAU
	elevation := math.PI / 2 - f32(16) / PANORAMA_HEIGHT * math.PI
	expected := vmath.Vec3 {
		math.cos(elevation) * math.sin(azimuth),
		math.sin(elevation),
		-math.cos(elevation) * math.cos(azimuth),
	}
	testing.expectf(
		t,
		vmath.dot(sun.toward, expected) > 0.995,
		"sun %v, expected %v",
		sun.toward,
		expected,
	)

	reflected :: proc(environment: ^environments.Map, direction: vmath.Vec3) -> vmath.Vec3 {
		u, v := vmath.octahedral_uv({f64(direction.x), f64(direction.y), f64(direction.z)})
		return environments.sample(environment, f32(u), f32(v), 0)
	}
	sides := []struct {
		direction: vmath.Vec3,
		channel:   int,
	}{{{1, 0, 0}, 0}, {{-1, 0, 0}, 2}, {{0, 1, 0}, 1}}
	for side in sides {
		// Not the irradiance: the sun dominates it on the sides it lights.
		for got in ([]vmath.Vec3{environments.seen(&env, side.direction), reflected(&env.specular, side.direction)}) {
			strongest := max(got.x, got.y, got.z)
			testing.expectf(t, got[side.channel] == strongest, "%v: %v", side.direction, got)
		}
	}

	// Its light is in the sun now, not in what the surfaces reflect.
	shown, lighting := environments.seen(&env, expected).x, reflected(&env.specular, expected).x
	testing.expectf(t, shown > 100, "seen %v", shown)
	testing.expectf(t, lighting < 3, "lighting %v", lighting)
}

// A light patch of `width` x `width` pixels on the equator of a dim surrounding.
@(private = "file")
patch_panorama :: proc(width: int, brightness: f32) -> [][3]f32 {
	pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
	slice.fill(pixels, [3]f32{0.35, 0.35, 0.35})
	for y in (PANORAMA_HEIGHT - width) / 2 ..< (PANORAMA_HEIGHT + width) / 2 {
		for x in (PANORAMA_WIDTH - width) / 2 ..< (PANORAMA_WIDTH + width) / 2 {
			pixels[y * PANORAMA_WIDTH + x] = {brightness, brightness / 2, brightness / 4}
		}
	}
	return pixels
}

// Turning takes the picture along: what was ahead (-Z) is seen a quarter turn round.
// Raising moves the sun alone, and leaves plain sky where it was.
@(test)
test_the_sun_moves_in_the_picture :: proc(t: ^testing.T) {
	pixels := patch_panorama(2, 2000)
	defer delete(pixels)
	env, _, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
	defer environments.destroy_ibl(&env)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, has_sun, "a sun")

	ahead, side, up := vmath.Vec3{0, 0, -1}, vmath.Vec3{-1, 0, 0}, vmath.Vec3{0, 1, 0}
	bright, sky := environments.seen(&env, ahead), environments.seen(&env, side)
	testing.expectf(t, bright.x > 100 * sky.x, "sun %v, sky %v", bright, sky)

	env.turn = environments.turn_by(math.PI / 2)
	testing.expectf(
		t,
		vmath.length(environments.seen(&env, side) - bright) < 0.01 * bright.x,
		"turned",
	)
	testing.expectf(
		t,
		vmath.length(environments.seen(&env, ahead) - sky) < 0.01,
		"%v",
		environments.seen(&env, ahead),
	)

	env.turn = {}
	testing.expect_value(t, environments.set_daylight(&env, up), asset.Error.None)
	left, raised := environments.seen(&env, ahead), environments.seen(&env, up)
	testing.expectf(t, left.x < 2 * environments.seen(&env, side).x, "left behind %v", left)
	testing.expectf(t, raised.x > 100 * environments.seen(&env, side).x, "raised %v", raised)
}

// The glow around a small sun is in the reflections, at every roughness, and leaves
// its old place with the sun.
@(test)
test_the_glow_in_reflections_moves_with_the_sun :: proc(t: ^testing.T) {
	pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
	defer delete(pixels)
	for &pixel, i in pixels {
		x, y := i % PANORAMA_WIDTH - PANORAMA_WIDTH / 2, i / PANORAMA_WIDTH - 20
		distance := math.sqrt(f32(x * x + y * y))
		pixel = 0.35 + 3 * max(0, 1 - distance / 7)
		if distance < 1 {
			pixel = 5000
		}
	}

	env, sun, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
	defer environments.destroy_ibl(&env)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, has_sun && !sun.reflected && !env.glow.open_sky, "a small lamp")

	look :: proc(env: ^environments.Ibl, direction: vmath.Vec3, lod: f32) -> f32 {
		uv := vmath.octahedral_encode(direction)
		return environments.sample(&env.specular, uv.x, uv.y, lod).x
	}
	there := vmath.normalize(vmath.Vec3{0, 2, 1})
	aside := vmath.normalize(vmath.Vec3{1, -0.5, 0})
	for lod in ([]f32{0, 1, 2, 3}) {
		testing.expect_value(t, environments.set_daylight(&env, {}), asset.Error.None)
		glow, sky := look(&env, sun.toward, lod), look(&env, aside, lod)
		testing.expectf(t, glow > 1.5 * sky, "level %v: glow %v, sky %v", lod, glow, sky)

		testing.expect_value(t, environments.set_daylight(&env, there), asset.Error.None)
		left, moved := look(&env, sun.toward, lod), look(&env, there, lod)
		testing.expectf(t, left < 1.15 * sky, "level %v: %v left over %v", lod, left, sky)
		testing.expectf(t, abs(moved / glow - 1) < 0.2, "level %v: %v of %v", lod, moved, glow)
	}
}

// Under a blue sky a sinking sun reddens and the light fades, and it all comes back
// with the sun. A lamp in a grey room is not the sun, wherever it goes.
@(test)
test_daylight_follows_the_sun_in_an_open_sky :: proc(t: ^testing.T) {
	for outdoors in ([]bool{true, false}) {
		pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
		defer delete(pixels)
		slice.fill(pixels, [3]f32{0.2, 0.3, 0.6} if outdoors else {0.35, 0.35, 0.35})
		for y in 14 ..< 16 {
			for x in 63 ..< 65 {
				pixels[y * PANORAMA_WIDTH + x] = 2000
			}
		}

		env, sun, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
		defer environments.destroy_ibl(&env)
		testing.expect_value(t, err, asset.Error.None)
		testing.expect(t, has_sun && !sun.reflected, "a small sun")
		photographed := slice.clone(env.irradiance.texels)
		defer delete(photographed)

		aside := vmath.Vec3{1, 0, 0}
		sky := environments.seen(&env, aside)
		low := vmath.normalize(vmath.Vec3{sun.toward.x, 0.07, sun.toward.z})
		testing.expect_value(t, environments.set_daylight(&env, low), asset.Error.None)
		changed := !slice.equal(env.irradiance.texels, photographed)
		testing.expectf(t, changed, "outdoors %v: the glow moved", outdoors)
		if outdoors {
			light := env.daylight.sun
			testing.expectf(t, light.r > 1.5 * light.g && light.g > 1.5 * light.b, "sun %v", light)
			for texel, i in env.irradiance.texels {
				dimmer := texel.b > 0 && texel.b < photographed[i].b
				testing.expectf(t, dimmer, "%v of %v", texel, photographed[i])
			}
		} else {
			testing.expect_value(t, environments.seen(&env, aside), sky)
		}

		testing.expect_value(t, environments.set_daylight(&env, {}), asset.Error.None)
		testing.expect(t, slice.equal(env.irradiance.texels, photographed), "light restored")
		testing.expect_value(t, environments.seen(&env, aside), sky)
	}
}

// Without memory for the second copy of the light the sun stays, and can move later.
@(test)
test_daylight_survives_running_out_of_memory :: proc(t: ^testing.T) {
	pixels := make([][3]f32, PANORAMA_WIDTH * PANORAMA_HEIGHT)
	defer delete(pixels)
	slice.fill(pixels, [3]f32{0.2, 0.3, 0.6})
	for y in 14 ..< 16 {
		for x in 63 ..< 65 {
			pixels[y * PANORAMA_WIDTH + x] = 2000
		}
	}

	env, sun, _, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
	defer environments.destroy_ibl(&env)
	testing.expect_value(t, err, asset.Error.None)
	photographed := slice.clone(env.specular.texels)
	defer delete(photographed)

	low := vmath.normalize(vmath.Vec3{sun.toward.x, 0.07, sun.toward.z})
	allocator := env.specular.allocator
	env.specular.allocator = {
		procedure = proc(
			_: rawptr,
			_: runtime.Allocator_Mode,
			_, _: int,
			_: rawptr,
			_: int,
			_: runtime.Source_Code_Location,
		) -> (
			[]byte,
			runtime.Allocator_Error,
		) {
			return nil, .Out_Of_Memory
		},
	}
	testing.expect_value(t, environments.set_daylight(&env, low), asset.Error.AllocationFailed)
	env.specular.allocator = allocator

	testing.expect_value(t, environments.set_daylight(&env, low), asset.Error.None)
	testing.expect(t, !slice.equal(env.specular.texels, photographed), "the sun moved")
	testing.expect_value(t, environments.set_daylight(&env, {}), asset.Error.None)
	testing.expect(t, slice.equal(env.specular.texels, photographed), "light restored")
}

// A small sun becomes a light as strong as its patch, in its colour. A large lamp
// does too, but stays visible in what surfaces reflect.
@(test)
test_panorama_light_moves_into_the_sun :: proc(t: ^testing.T) {
	for c in ([]struct {
			width:      int,
			brightness: f32,
			reflected:  bool,
		}{{2, 2000, false}, {12, 40, true}}) {
		pixels := patch_panorama(c.width, c.brightness)
		defer delete(pixels)
		env, sun, has_sun, err := build(pixels, PANORAMA_WIDTH, PANORAMA_HEIGHT, 1)
		defer environments.destroy_ibl(&env)
		testing.expect_value(t, err, asset.Error.None)
		testing.expect(t, has_sun, "a sun")
		testing.expectf(t, sun.reflected == c.reflected, "%d: size %v", c.width, sun.size)
		testing.expectf(t, vmath.dot(sun.toward, {0, 0, -1}) > 0.9999, "toward %v", sun.toward)

		// The picture's exposure shows in how bright the patch is seen.
		u, v := vmath.octahedral_uv({0, 0, -1})
		scale := environments.look(&env.backdrop, {f32(u), f32(v)}).x / c.brightness
		side := math.TAU / f32(PANORAMA_WIDTH) * f32(c.width)
		want := c.brightness * scale * side * side
		testing.expectf(
			t,
			sun.radiance.r < want && sun.radiance.r > 0.7 * want,
			"%d: radiance %v of %v",
			c.width,
			sun.radiance,
			want,
		)
		testing.expectf(t, abs(sun.radiance.b / sun.radiance.r - 0.25) < 0.01, "%v", sun.radiance)

		shown := environments.sample(&env.specular, f32(u), f32(v), 0).x
		testing.expectf(t, (shown > 5) == c.reflected, "%d: reflection %v", c.width, shown)
		// Facing it, the sky alone must not light like the lamp did.
		rest := environments.sample(&env.irradiance, f32(u), f32(v), 0).x
		testing.expectf(t, rest < sun.radiance.r / math.PI, "%d: %v left", c.width, rest)
	}
}
