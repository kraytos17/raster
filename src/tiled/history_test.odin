package tiled

import "core:math"
import "core:simd"
import "core:testing"
import "src:camera"
import "src:framebuffer"
import "src:gltf"
import meshes "src:mesh"
import "src:pbr"
import "src:texture"

@(private = "file")
WIDTH :: 128

@(private = "file")
HEIGHT :: 96

// A wall behind a post, in different colours, and what is needed to draw them.
@(private = "file")
Stage :: struct {
	state:    State,
	textures: [2]texture.Texture,
	meshes:   [2]meshes.Mesh,
	light:    [1]gltf.Light,
}

@(private = "file")
stage_init :: proc(t: ^testing.T, stage: ^Stage) {
	testing.expect(t, state_init(&stage.state, 2), "state init")
	for color, i in ([2]u32{0xFF4040E0, 0xFFE04040}) {
		err: texture.Error
		stage.textures[i], err = texture.init(1, 1, []u32{color}, .Tiled_4x4, .Srgb)
		testing.expect_value(t, err, texture.Error.None)
	}
	append_quad(&stage.meshes[0], {-6, -6}, {6, 6}, -2)
	append_quad(&stage.meshes[1], {-0.3, -6}, {0.3, 6}, 0)
	stage.light = {{kind = .Directional, color = {1, 1, 1}, intensity = 2, direction = {0, 0, -1}}}
}

@(private = "file")
stage_destroy :: proc(stage: ^Stage) {
	for i in 0 ..< 2 {
		texture.destroy(&stage.textures[i])
		meshes.destroy(&stage.meshes[i])
	}
	state_destroy(&stage.state)
}

// Draws the stage; the caller owns the frame.
@(private = "file")
shoot :: proc(
	t: ^testing.T,
	stage: ^Stage,
	x: f32,
	contrast: f32,
	width := WIDTH,
	height := HEIGHT,
) -> framebuffer.Framebuffer {
	fb, err := framebuffer.init_ex(width, height, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	draws: [2]Draw
	for &draw, i in draws {
		draw = {
			mesh = &stage.meshes[i],
			textures = { slots = #partial {.Base_Color = &stage.textures[i]}, lights = stage.light[:] },
			material = pbr.material_default(),
		}
	}
	cam := camera.Camera {
		position = {x, 0, 3},
	}
	testing.expect(t, draw(&fb, draws[:], cam, &stage.state, {.Pbr, false, true, 0, contrast, nil}), "draw")
	return fb
}

// How many colours of two frames are further apart than `share` of their brightness.
@(private = "file")
differing :: proc(a, b: ^framebuffer.Framebuffer, share: f32) -> (count: int) {
	for pixel, i in a.hdr {
		for c in 0 ..< 3 {
			value, other := pixel[c], b.hdr[i][c]
			count += int(!(abs(value - other) <= share * max(value, other)))
		}
	}
	return count
}

// Marks the pixels the next frame would reuse, by less than it takes to be refused.
@(private = "file")
mark :: proc(stage: ^Stage) {
	history := &stage.state.history
	for &pixel in history.planes[history.last] {
		pixel *= simd.f32x4{1.05, 1.05, 1.05, 1}
	}
}

@(test)
test_a_still_view_reuses_three_quarters :: proc(t: ^testing.T) {
	stage: Stage
	stage_init(t, &stage)
	defer stage_destroy(&stage)
	full := shoot(t, &stage, 0, 0)
	defer framebuffer.destroy(&full)
	for frame in 0 ..< 5 {
		fb := shoot(t, &stage, 0, 0.1)
		defer framebuffer.destroy(&fb)
		testing.expectf(t, differing(&full, &fb, 1e-3) == 0, "frame %d differs", frame)
	}

	mark(&stage)
	marked := shoot(t, &stage, 0, 0.1)
	defer framebuffer.destroy(&marked)
	share := f32(differing(&full, &marked, 1e-2)) / f32(len(full.hdr) * 3)
	testing.expectf(t, share > 0.5 && share < 0.76, "%.2f of the picture is reused", share)
}

// The post passes in front of the wall. Neither may leave its colour on the other.
@(test)
test_uncovered_surfaces_are_shaded :: proc(t: ^testing.T) {
	stage: Stage
	stage_init(t, &stage)
	defer stage_destroy(&stage)
	first := shoot(t, &stage, -0.5, 0.1)
	framebuffer.destroy(&first)
	for frame in 1 ..= 12 {
		x := -0.5 + f32(frame) * 0.07
		reused := shoot(t, &stage, x, 0.1)
		defer framebuffer.destroy(&reused)
		history := stage.state.history
		full := shoot(t, &stage, x, 0)
		defer framebuffer.destroy(&full)
		testing.expect_value(t, stage.state.history.last, history.last)
		wrong := differing(&full, &reused, 0.1)
		testing.expectf(t, wrong == 0, "frame %d: %d colours are off", frame, wrong)
	}
}

@(test)
test_a_changed_light_is_seen_at_once :: proc(t: ^testing.T) {
	stage: Stage
	stage_init(t, &stage)
	defer stage_destroy(&stage)
	before := shoot(t, &stage, 0, 0.1)
	framebuffer.destroy(&before)
	stage.light[0].intensity = 3
	reused := shoot(t, &stage, 0, 0.1)
	defer framebuffer.destroy(&reused)
	full := shoot(t, &stage, 0, 0)
	defer framebuffer.destroy(&full)
	testing.expect_value(t, differing(&full, &reused, 0), 0)
}

@(test)
test_a_forgotten_frame_or_another_size_is_not_read :: proc(t: ^testing.T) {
	stage: Stage
	stage_init(t, &stage)
	defer stage_destroy(&stage)
	for resized in ([2]bool{false, true}) {
		width := WIDTH / 2 if resized else WIDTH
		before := shoot(t, &stage, 0, 0.1)
		framebuffer.destroy(&before)
		mark(&stage)
		if !resized {
			stage.state.history.valid = false
		}
		reused := shoot(t, &stage, 0, 0.1, width)
		defer framebuffer.destroy(&reused)
		full := shoot(t, &stage, 0, 0, width)
		defer framebuffer.destroy(&full)
		testing.expect_value(t, differing(&full, &reused, 0), 0)
	}
}

// What an empty tile held two frames ago must not come back.
@(test)
test_a_surface_that_left_is_gone :: proc(t: ^testing.T) {
	stage: Stage
	stage_init(t, &stage)
	defer stage_destroy(&stage)
	for x in ([]f32{0, 0, 60, 60, 60, 0}) {
		fb := shoot(t, &stage, x, 0.1)
		defer framebuffer.destroy(&fb)
		history := &stage.state.history
		for pixel, i in history.planes[history.last] {
			kept := simd.extract(pixel, 3)
			if kept != fb.depth[i] || math.is_nan(kept) {
				testing.expectf(t, false, "x %v: pixel %d keeps depth %v", x, i, kept)
				return
			}
		}
	}
}
