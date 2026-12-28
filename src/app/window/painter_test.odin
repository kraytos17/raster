package window

import "core:slice"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "src:app/cli"
import "src:app/scene"
import "src:asset"
import "src:catalogue"
import "src:framebuffer"
import "src:tiled"

@(private = "file")
SIZE :: 96

// A window without a window: the test shape and all it takes to draw it.
@(private = "file")
Studio :: struct {
	d:     State,
	tiles: tiled.Renderer,
	names: [1]string,
}

@(private = "file")
studio_init :: proc(t: ^testing.T, studio: ^Studio) {
	d := &studio.d
	testing.expect(t, tiled.renderer_init(&studio.tiles, 2), "renderer")
	options, _ := cli.parse({})
	d.model = new(Model)
	ok, err := model_load(d.model, options, scene.TEST_SHAPE)
	testing.expect(t, ok, "model")
	testing.expect_value(t, err, asset.Error.None)
	fb_err: framebuffer.Error
	d.fb, fb_err = framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	d.tiles = &studio.tiles
	d.settings = {
		soft_shadows = true,
		environment  = true,
		supersample  = true,
	}
	append(&d.models, scene.TEST_SHAPE)
	ground := &d.model.ground
	d.orbit = orbit_init(
		d.model.assets.submeshes[:],
		ground.center,
		ground.radius,
		1,
		catalogue.DEFAULT_VIEW,
	)
	update_shadows(d.model, d.tiles, true)
	d.painter.canvas = {d.tiles, &d.fb, &d.samples, &d.refine}
}

@(private = "file")
studio_destroy :: proc(studio: ^Studio) {
	d := &studio.d
	painter_destroy(&d.painter)
	model_destroy(d.model)
	free(d.model)
	delete(d.models)
	framebuffer.destroy(&d.fb)
	framebuffer.destroy(&d.samples)
	framebuffer.accumulator_destroy(&d.refine)
	tiled.renderer_destroy(&studio.tiles)
}

// The next finished picture, however long it takes.
@(private = "file")
await :: proc(t: ^testing.T, d: ^State, loc := #caller_location) -> ^Drawn {
	drawn, ok := painter_take(&d.painter, 60 * time.Second)
	testing.expect(t, ok, "a picture", loc = loc)
	testing.expect(t, drawn.failure.what == "", drawn.failure.what, loc = loc)
	return drawn
}

@(test)
test_pictures_are_the_same_from_the_background :: proc(t: ^testing.T) {
	studio := new(Studio)
	defer free(studio)
	studio_init(t, studio)
	defer studio_destroy(studio)
	d := &studio.d
	kinds := [3]Shot_Kind{.Resting, .Sample, .Sample}
	pictures: [3][]u32
	defer for picture in pictures {
		delete(picture)
	}
	for background in ([]bool{false, true}) {
		if background {
			painter_start(&d.painter)
		}
		for kind, i in kinds {
			shot := shot_of(d, kind)
			shot.sample = max(i - 1, 0)
			shot.changed = i == 0
			painter_ask(&d.painter, shot)
			drawn := await(t, d)
			if !background {
				pictures[i] = slice.clone(drawn.pixels[:])
			} else {
				testing.expectf(t, slice.equal(pictures[i], drawn.pixels[:]), "picture %d", i)
			}
		}
	}
	testing.expect(t, pictures[0][0] != pictures[0][SIZE * SIZE / 2 + SIZE / 2], "something shows")
}

// A change must wait for the painter, and nothing drawn before it may be shown after.
@(test)
test_changes_are_seen_at_once_and_only_then :: proc(t: ^testing.T) {
	studio := new(Studio)
	defer free(studio)
	studio_init(t, studio)
	defer studio_destroy(studio)
	d := &studio.d
	painter_start(&d.painter)
	brightness :: proc(drawn: ^Drawn) -> (sum: int) {
		for pixel in drawn.pixels {
			sum += int(pixel >> 8 & 0xFF)
		}
		return sum
	}

	material := &d.model.assets.submeshes[0].material.factors
	light: [2]int
	for round in 0 ..< 60 {
		still(d)
		{
			sync.guard(&d.painter.mutex)
			testing.expect(t, !d.painter.busy, "nothing is being drawn any more")
		}
		_, stale := painter_take(&d.painter)
		testing.expect(t, !stale, "a picture from before the change")
		bright := round % 2 == 1
		material.base_color = {1, 1, 1} if bright else {0.05, 0.05, 0.05}
		for _ in 0 ..= round % 4 {
			shot := shot_of(d, .Moving)
			shot.changed, shot.reuse, shot.simpler = d.forget, true, true
			d.forget = false
			painter_ask(&d.painter, shot)
		}
		// Now and then the next change comes while it is still being drawn.
		if round % 5 == 4 {
			for painter_has_next(&d.painter) {
				thread.yield()
			}
			continue
		}
		seen := brightness(await(t, d))
		if light[int(bright)] == 0 {
			light[int(bright)] = seen
		}
		off := abs(seen - light[int(bright)])
		testing.expectf(t, off * 100 < seen, "round %d: %d, not %v", round, seen, light)
	}
	testing.expectf(t, light[1] > 2 * light[0], "the change shows: %v", light)
}

@(test)
test_a_shot_that_was_not_begun_hands_on_its_change :: proc(t: ^testing.T) {
	studio := new(Studio)
	defer free(studio)
	studio_init(t, studio)
	defer studio_destroy(studio)
	d := &studio.d
	painter_start(&d.painter)
	first := shot_of(d, .Resting)
	painter_ask(&d.painter, first)
	second := shot_of(d, .Moving)
	second.changed, second.fresh = true, true
	painter_ask(&d.painter, second)
	third := shot_of(d, .Moving)
	painter_ask(&d.painter, third)
	changed, fresh := false, false
	for painter_has_next(&d.painter) || !(changed && fresh) {
		drawn, ok := painter_take(&d.painter, 10 * time.Second)
		if !ok {
			break
		}
		changed ||= drawn.shot.changed
		fresh ||= drawn.shot.fresh
	}
	testing.expect(t, changed && fresh, "neither is lost")
}
