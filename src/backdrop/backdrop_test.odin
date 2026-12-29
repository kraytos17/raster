package backdrop

import "core:math"
import "core:slice"
import "core:testing"
import "src:camera"
import environments "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:shadow"
import "src:tiled"
import "src:vmath"

// Draws with the renderer's workers and the soft shadow it last drew, if any.
@(private = "file")
draw_with :: proc(
	fb: ^framebuffer.Framebuffer,
	cam: camera.Camera,
	renderer: ^tiled.Renderer,
	scenery: Scenery,
	behind := false,
	cache: ^Cache = nil,
) {
	soft_shadow, _ := renderer.state.active.(^shadow.Soft)
	draw(fb, cam, &renderer.state.executor, soft_shadow, scenery, behind, cache)
}

@(test)
test_display_to_hdr_table_matches_the_curve :: proc(t: ^testing.T) {
	worst: f32
	for i in 0 ..= 4000 {
		v := f32(i) / 4000 * 0.98
		exact := hdr_exact(v)
		got := hdr_from_display({v, v, v}).x
		worst = max(worst, abs(got - exact) / max(exact, 0.01))
	}
	testing.expectf(t, worst < 0.002, "off by %v of the value", worst)
}

// Orbiting a model that stands on the floor: the floor is whole in the usual
// views, gone from underneath and upside down, and never changes in a jump.
@(test)
test_floor_fades_smoothly_around_an_orbit :: proc(t: ^testing.T) {
	ground := Ground {
		center = {0, 1, 0},
		radius = 1.5,
		height = 0,
	}
	strength :: proc(ground: ^Ground, pitch: f32) -> f32 {
		forward, up := camera.direction({pitch = pitch})
		return floor_strength(ground.center - forward * 5, up, ground)
	}

	testing.expect_value(t, strength(&ground, -0.22), f32(1))
	testing.expect_value(t, strength(&ground, -math.PI / 2), f32(1))
	testing.expect_value(t, strength(&ground, 0.6), f32(0))
	testing.expect_value(t, strength(&ground, -2.4), f32(0))

	STEP :: 0.005
	previous := strength(&ground, -math.PI)
	for pitch := f32(-math.PI); pitch <= math.PI; pitch += STEP {
		current := strength(&ground, pitch)
		testing.expectf(
			t,
			abs(current - previous) < 0.05,
			"pitch %v: %v to %v",
			pitch,
			previous,
			current,
		)
		previous = current
	}
}

// A horizontal square of half width `half` at height `y`.
@(private = "file")
square :: proc(half, y: f32) -> (sub: gltf.Submesh) {
	append(
		&sub.mesh.positions,
		vmath.Vec3{-half, y, -half},
		vmath.Vec3{half, y, -half},
		vmath.Vec3{half, y, half},
		vmath.Vec3{-half, y, half},
	)
	append(&sub.mesh.indices, 0, 1, 2, 0, 2, 3)
	return sub
}

@(private = "file")
square_destroy :: proc(sub: ^gltf.Submesh) {
	delete(sub.mesh.positions)
	delete(sub.mesh.indices)
}

// The floor is under the lowest point, shaded by the closest thing over each
// spot and open away from everything.
@(test)
test_ground_contact_shades_what_stands_on_the_floor :: proc(t: ^testing.T) {
	// A small square on the floor, then a large one some way above it.
	parts := [2]gltf.Submesh{square(1, 0.5), square(4, 3)}
	defer for &part in parts {
		square_destroy(&part)
	}

	mins, maxs := bounds(parts[:])
	testing.expect_value(t, mins, vmath.Vec3{-4, 0.5, -4})
	testing.expect_value(t, maxs, vmath.Vec3{4, 3, 4})

	ground := ground_init(parts[:])
	defer ground_destroy(&ground)
	testing.expect_value(t, ground.height, f32(0.5))
	testing.expect_value(t, ground.center, vmath.Vec3{0, 1.75, 0})

	size := int(math.sqrt(f32(len(ground.contact))))
	at :: proc(ground: ^Ground, size: int, x, z: f32) -> f32 {
		cell := proc(v, span: f32, size: int) -> int {
			return int((v / span + 0.5) * f32(size))
		}
		return ground.contact[cell(z, ground.span, size) * size + cell(x, ground.span, size)]
	}
	testing.expectf(t, at(&ground, size, 0, 0) > 0.95, "under: %v", at(&ground, size, 0, 0))
	faint := at(&ground, size, 3, 3)
	testing.expectf(t, faint > 0.02 && faint < 0.2, "under the high one: %v", faint)
	testing.expectf(t, at(&ground, size, 6, 6) < 0.01, "open: %v", at(&ground, size, 6, 6))
	// Soft edge.
	edge := at(&ground, size, 1, 0)
	testing.expectf(t, edge > 0.2 && edge < 0.8, "edge: %v", edge)
}

@(private = "file")
render :: proc(
	t: ^testing.T,
	width, height, workers: int,
	cam: camera.Camera,
	scenery: Scenery,
) -> [][3]f32 {
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, workers), "renderer")
	defer tiled.renderer_destroy(&renderer)
	fb, err := framebuffer.init_ex(width, height, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	slice.fill(fb.depth, 0.5)
	slice.fill(fb.hdr, [3]f32{-1, -1, -1})

	draw_with(&fb, cam, &renderer, scenery)
	for depth in fb.depth {
		testing.expect_value(t, depth, f32(0))
	}
	// The dither may take a black channel a hair below zero; -1 is what was there.
	for pixel, i in fb.hdr {
		for c in 0 ..< 3 {
			testing.expectf(
				t,
				pixel[c] > -0.01,
				"%v channel %d not written: %v",
				scenery.style,
				i * 3 + c,
				pixel[c],
			)
		}
	}
	return slice.clone(fb.hdr)
}

// A panorama is its own floor: nothing is painted over it, the model only darkens the
// ground it touches.
@(test)
test_a_panorama_is_only_shaded_by_the_model :: proc(t: ^testing.T) {
	WIDTH :: 160
	HEIGHT :: 90
	parts := [1]gltf.Submesh{square(1, 0)}
	defer square_destroy(&parts[0])
	ground := ground_init(parts[:])
	defer ground_destroy(&ground)
	texels: [9][4]f16
	slice.fill(texels[:], [4]f16{0.4, 0.4, 0.4, 0})
	environment := environments.Ibl {
		backdrop = {size = 1, texels = texels[:]},
	}
	// Down at the model, with the ground well away from it in the corners.
	cam := camera.Camera {
		position = {0, 6, 0},
		pitch    = -math.PI / 2,
		fov_y    = 1.2,
	}
	scenery := Scenery {
		style       = .Sky,
		environment = &environment,
		vantage     = 2,
	}
	open := render(t, WIDTH, HEIGHT, 2, cam, scenery)
	defer delete(open)
	scenery.ground = &ground
	shaded := render(t, WIDTH, HEIGHT, 2, cam, scenery)
	defer delete(shaded)

	at :: proc(x, y: int) -> int {
		return y * WIDTH + x
	}
	middle, corner := at(WIDTH / 2, HEIGHT / 2), at(3, 3)
	testing.expectf(
		t,
		shaded[middle][0] < 0.3 * open[middle][0],
		"under it: %v",
		shaded[middle][0],
	)
	testing.expectf(
		t,
		abs(shaded[corner][0] / open[corner][0] - 1) < 0.01,
		"away from it: %v of %v",
		shaded[corner][0],
		open[corner][0],
	)
}

// A red sky with nothing below it: its own light falls on a grey ground, which turns
// red again toward the horizon, and the sky stays as it was.
@(test)
test_a_mere_sky_gets_a_plain_ground :: proc(t: ^testing.T) {
	SIDE :: 64
	parts := [1]gltf.Submesh{square(1, 0)}
	defer square_destroy(&parts[0])
	ground := ground_init(parts[:])
	defer ground_destroy(&ground)
	red: [9][4]f16
	slice.fill(red[:], [4]f16{1, 0, 0, 0})
	grey: [9][4]f32
	slice.fill(grey[:], [4]f32{1, 1, 1, 0})
	levels := [1]environments.Level{{1, 1, 3, 0}}
	environment := environments.Ibl {
		backdrop = {size = 1, texels = red[:]},
		irradiance = {levels = levels[:], texels = grey[:]},
	}
	cam := camera.Camera {
		position = {0, 1, 0},
	}
	scenery := Scenery {
		style       = .Sky,
		environment = &environment,
	}
	open := render(t, SIDE, SIDE, 2, cam, scenery)
	defer delete(open)
	scenery.ground = &ground
	shown := render(t, SIDE, SIDE, 2, cam, scenery)
	defer delete(shown)

	half := SIDE / 2 * SIDE
	testing.expect(t, slice.equal(open[:half], shown[:half]), "ground in the sky")
	near, far := SIDE * SIDE - 1, SIDE / 2 * SIDE + 1
	testing.expectf(t, shown[near][2] > 0.1, "no grey ground: %v", shown[near])
	testing.expectf(t, shown[far][2] < 0.02, "no haze: %v", shown[far])
}

// Behind surfaces it changes only what they leave open, to the same colours.
@(test)
test_scenery_goes_behind_what_is_drawn :: proc(t: ^testing.T) {
	WIDTH :: 173
	HEIGHT :: 41
	parts := [1]gltf.Submesh{square(1, 0)}
	defer square_destroy(&parts[0])
	ground := ground_init(parts[:])
	defer ground_destroy(&ground)
	texels: [9][4]f16
	slice.fill(texels[:], [4]f16{0.4, 0.5, 0.6, 0})
	environment := environments.Ibl {
		backdrop = {size = 1, texels = texels[:]},
	}
	cam := camera.Camera {
		position = {0, 1, 0},
	}
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)
	fb, err := framebuffer.init_ex(WIDTH, HEIGHT, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	for panorama in ([]bool{false, true}) {
		scenery := Scenery {
			style   = .Studio,
			ground  = &ground,
			vantage = 2,
		}
		if panorama {
			scenery.style, scenery.environment = .Sky, &environment
		}

		whole := render(t, WIDTH, HEIGHT, 2, cam, scenery)
		defer delete(whole)
		slice.fill(fb.hdr, [3]f32{-1, -1, -1})
		for &depth, i in fb.depth {
			// Wide and narrow pieces, and a whole band.
			x, y := i % WIDTH, i / WIDTH
			covered := x < 60 || x % 7 == 0 || y >= 8 && y < 16
			depth = 0.5 if covered else 0
		}
		draw_with(&fb, cam, &renderer, scenery, true)
		for depth, i in fb.depth {
			got := fb.hdr[i][0]
			testing.expectf(
				t,
				got == (-1 if depth != 0 else whole[i][0]),
				"panorama %v, pixel %d: %v",
				panorama,
				i,
				got,
			)
		}
	}
}

// Kept for a view drawn several times, the scenery is laid behind whatever each
// picture leaves open, until the caller or the size says it is another view.
@(test)
test_kept_scenery_is_drawn_once_per_view :: proc(t: ^testing.T) {
	WIDTH :: 173
	HEIGHT :: 41
	cam := camera.Camera {
		position = {0, 1, 0},
	}
	parts := [1]gltf.Submesh{square(1, 0)}
	defer square_destroy(&parts[0])
	ground := ground_init(parts[:])
	defer ground_destroy(&ground)
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)
	cache: Cache
	defer cache_destroy(&cache)

	studio := Scenery {
		style  = .Studio,
		ground = &ground,
	}
	night := Scenery {
		style  = .Night,
		ground = &ground,
	}

	// Draws `scenery` behind surfaces in every `every`th column, and expects `shown`
	// in the other pixels.
	behind :: proc(
		t: ^testing.T,
		fb: ^framebuffer.Framebuffer,
		renderer: ^tiled.Renderer,
		cache: ^Cache,
		cam: camera.Camera,
		scenery: Scenery,
		every: int,
		shown: [][3]f32,
		loc := #caller_location,
	) {
		slice.fill(fb.hdr, [3]f32{-1, -1, -1})
		for &depth, i in fb.depth {
			depth = 0.5 if i % fb.width % every == 0 else 0
		}
		draw_with(fb, cam, renderer, scenery, true, cache)
		wrong := 0
		for pixel, i in fb.hdr {
			if pixel != ([3]f32{-1, -1, -1} if fb.depth[i] != 0 else shown[i]) {
				wrong += 1
			}
		}
		testing.expectf(t, wrong == 0, "%d values", wrong, loc = loc)
	}

	for size in ([][2]int{{WIDTH, HEIGHT}, {WIDTH - 40, HEIGHT - 9}}) {
		fb, err := framebuffer.init_ex(size.x, size.y, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		first := render(t, size.x, size.y, 2, cam, studio)
		defer delete(first)
		second := render(t, size.x, size.y, 2, cam, night)
		defer delete(second)

		behind(t, &fb, &renderer, &cache, cam, studio, 7, first)
		// An offset picture opens other pixels, and still gets the kept scenery.
		offset := cam
		offset.jitter = {0.4, -0.3}
		behind(t, &fb, &renderer, &cache, offset, night, 3, first)
		cache.kept = false
		behind(t, &fb, &renderer, &cache, cam, night, 7, second)
		// The next size finds the cache still marked as kept, and must not use it.
	}
}

// Odd sizes, any worker count: the same pixels. A floor shows only below the
// horizon, and Sky without an environment is the Studio sweep.
@(test)
test_draw_covers_the_frame_the_same_for_any_worker_count :: proc(t: ^testing.T) {
	WIDTH :: 45
	HEIGHT :: 31
	// Level, right over the floor's middle: its mirror image behind the eye must
	// not show in the sky.
	cam := camera.Camera {
		position = {0, 1, 0},
	}
	parts := [1]gltf.Submesh{square(1, 0)}
	defer square_destroy(&parts[0])
	ground := ground_init(parts[:])
	defer ground_destroy(&ground)

	for style in Style {
		scenery := Scenery {
			style  = style,
			ground = &ground,
		}
		one := render(t, WIDTH, HEIGHT, 1, cam, scenery)
		defer delete(one)
		four := render(t, WIDTH, HEIGHT, 4, cam, scenery)
		defer delete(four)
		testing.expectf(t, slice.equal(one, four), "%v: workers differ", style)

		scenery.ground = nil
		open := render(t, WIDTH, HEIGHT, 1, cam, scenery)
		defer delete(open)
		half := HEIGHT / 2 * WIDTH
		testing.expectf(t, slice.equal(one[:half], open[:half]), "%v: floor in the sky", style)
		testing.expectf(t, !slice.equal(one[half:], open[half:]), "%v: no floor", style)
	}

	studio := render(t, WIDTH, HEIGHT, 1, cam, {style = .Studio})
	defer delete(studio)
	bare_sky := render(t, WIDTH, HEIGHT, 1, cam, {style = .Sky})
	defer delete(bare_sky)
	night := render(t, WIDTH, HEIGHT, 1, cam, {style = .Night})
	defer delete(night)
	testing.expect(t, slice.equal(studio, bare_sky), "Sky without an environment")
	testing.expect(t, !slice.equal(studio, night), "Night")

	// With surroundings, Sky shows them: red here.
	texels: [9][4]f16 // one texel and its border
	slice.fill(texels[:], [4]f16{4, 0, 0, 0})
	environment := environments.Ibl {
		backdrop = {size = 1, texels = texels[:]},
	}
	sky := render(t, WIDTH, HEIGHT, 1, cam, {style = .Sky, environment = &environment})
	defer delete(sky)
	for pixel, i in sky {
		testing.expectf(t, pixel[0] > 10 * pixel[2], "pixel %d is not red", i)
	}
}
