package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import cameras "src:camera"
import "src:framebuffer"
import "src:images"
import "src:post"
import "src:render"
import "src:tiled"
import "src:vmath"

@(private = "file")
Motion :: enum {
	Turn,
	Strafe,
	Fly,
	Orbit,
}

@(private = "file", rodata)
MOTION_KEYS := [Motion]string {
	.Turn   = "turn",
	.Strafe = "strafe",
	.Fly    = "fly",
	.Orbit  = "orbit",
}

// Frames of a camera at 30 per second, turning by half a radian in each.
@(private = "file")
FRAME_SECONDS :: 1.0 / 30

@(private = "file")
TURN_SPEED :: 0.5

@(private = "file")
MOVING_REPEATS :: 3

// How far a colour may be off by default to be reused.
@(private = "file")
REUSE_CONTRAST :: 0.1

@(private = "file")
moved_camera :: proc(start: cameras.Camera, motion: Motion, seconds: f32) -> cameras.Camera {
	cam := start
	speed := cameras.movement_speed(start)
	forward, up := cameras.direction(start)
	switch motion {
	case .Turn:
		cam.yaw += TURN_SPEED * seconds
	case .Strafe:
		cam.position += vmath.cross(forward, up) * (speed * seconds)
	case .Fly:
		cam.position += forward * (speed * seconds)
	case .Orbit:
		cam.yaw += TURN_SPEED * seconds
		now, _ := cameras.direction(cam)
		focus := start.focus.?
		cam.position = focus - now * vmath.length(start.position - focus)
	}
	return cam
}

// The view RASTER_VIEW describes: position, yaw, pitch, field of view, near and far.
@(private = "file")
given_view :: proc() -> (cam: cameras.Camera, given: bool) {
	text := os.get_env_alloc("RASTER_VIEW", context.temp_allocator)
	if text == "" {
		return {}, false
	}

	numbers: [8]f32
	fields := strings.fields(text, context.temp_allocator)
	if len(fields) != len(numbers) {
		bench_usage_error("RASTER_VIEW needs x y z yaw pitch fov near far")
	}
	for field, i in fields {
		ok: bool
		numbers[i], ok = strconv.parse_f32(field)
		if !ok {
			bench_usage_error("RASTER_VIEW needs x y z yaw pitch fov near far")
		}
	}
	return {
			position = {numbers[0], numbers[1], numbers[2]},
			yaw = numbers[3],
			pitch = numbers[4],
			fov_y = numbers[5],
			near_plane = numbers[6],
			far_plane = numbers[7],
		},
		true
}

@(private = "file")
channel :: #force_inline proc(pixel: u32, shift: uint) -> f64 {
	return f64(pixel >> shift & 0xFF)
}

// How much the pixels of three frames in a row change their course, which is what
// flickering does and an even motion does not.
@(private = "file")
flicker :: proc(before, now, after: []u32) -> f64 {
	sum: f64
	for pixel, i in now {
		for shift := uint(0); shift < 24; shift += 8 {
			change :=
				channel(before[i], shift) - 2 * channel(pixel, shift) + channel(after[i], shift)
			sum += change * change
		}
	}
	return sum / f64(len(now) * 3)
}

// moving <path.glb> <turn|strafe|fly|orbit> [width height frames workers dump-prefix]:
// a moving camera with every pixel shaded and with pixels reused, and how far the
// pictures are apart.
run_moving :: proc(args: []string) {
	USAGE :: "moving <path.glb> <turn|strafe|fly|orbit> [width height frames workers dump-prefix]"
	if len(args) < 2 || args[0] == "obj" {
		bench_usage_error(USAGE)
	}

	motion_index, motion_found := slice.linear_search(
		slice.enumerated_array(&MOTION_KEYS),
		args[1],
	)
	if !motion_found {
		bench_usage_error(USAGE)
	}

	motion := Motion(motion_index)
	width := parse_extent(args, 2, 1280)
	height := parse_extent(args, 3, 720)
	frames := parse_extent(args, 4, 24, 3)
	workers := parse_extent(args, 5, 0, 0)
	contrast: f32 = REUSE_CONTRAST
	if text := os.get_env_alloc("RASTER_REUSE", context.temp_allocator); text != "" {
		ok: bool
		contrast, ok = strconv.parse_f32(text)
		if !ok {
			bench_usage_error("RASTER_REUSE has to be a number")
		}
	}

	scene: App_Bench_Scene
	app_scene_load(&scene, args[0], f32(width) / f32(height), workers)
	defer app_scene_destroy(&scene)
	fb, fb_err := framebuffer.init_ex(width, height, true)
	if fb_err != .None {
		bench_fail("framebuffer setup failed")
	}

	defer framebuffer.destroy(&fb)
	start, given := given_view()
	if !given {
		start = scene.camera
	}

	pictures: [2][]u32
	samples: [2][dynamic]f64
	for &picture in pictures {
		picture = make([]u32, width * height * frames)
	}
	defer for i in 0 ..< 2 {
		delete(pictures[i])
		delete(samples[i])
	}
	// Taking turns, so that a processor growing hot slows both alike.
	for repeat in 0 ..< MOVING_REPEATS {
		for i in 0 ..< 2 {
			tiled.forget_history(&scene.renderer)
			for frame in 0 ..< frames {
				scene.camera = moved_camera(start, motion, f32(frame) * FRAME_SECONDS)
				timings: render.Frame_Timings
				tick := time.tick_now()
				app_scene_draw(&scene, &fb, 0, &timings, contrast if i == 1 else 0)
				post.tonemap(&fb, &scene.renderer.state.executor)
				// The first one has nothing to reuse.
				if frame > 0 {
					append(&samples[i], time.duration_milliseconds(time.tick_since(tick)))
				}
				if repeat == 0 {
					copy(pictures[i][frame * width * height:], fb.color)
				}
				free_all(context.temp_allocator)
			}
		}
	}

	area := width * height
	worst := math.inf_f64(1)
	changes: [2]f64
	for frame in 1 ..< frames {
		squared: f64
		for pixel, i in pictures[0][frame * area:][:area] {
			other := pictures[1][frame * area + i]
			for shift := uint(0); shift < 24; shift += 8 {
				off := channel(pixel, shift) - channel(other, shift)
				squared += off * off
			}
		}
		if squared > 0 {
			worst = min(worst, 10 * math.log10(255 * 255 * f64(area * 3) / squared))
		}
		if frame < frames - 1 {
			for picture, i in pictures {
				changes[i] += flicker(
					picture[(frame - 1) * area:][:area],
					picture[frame * area:][:area],
					picture[(frame + 1) * area:][:area],
				)
			}
		}
	}

	full, reused := median(samples[0][:]), median(samples[1][:])
	fmt.printf(
		"moving %s %s %dx%d contrast=%.2f full=%.2f reused=%.2f saved=%.1f%% worst-psnr=%.2f flicker=%.3f of %.3f\n",
		args[0],
		args[1],
		width,
		height,
		contrast,
		full,
		reused,
		100 * (1 - reused / full),
		worst,
		math.sqrt(changes[1] / f64(frames - 2)),
		math.sqrt(changes[0] / f64(frames - 2)),
	)
	if len(args) > 6 {
		for name, i in ([2]string{"full", "reused"}) {
			image := images.Image {
				width  = width,
				height = height,
				pixels = pictures[i][(frames - 1) * area:],
			}
			if images.write_tga(fmt.tprintf("%s-%s.tga", args[6], name), image) != .None {
				bench_fail("could not write frame dump")
			}
		}
	}
}
