package window

import "core:testing"
import "src:app/window/content"
import "src:asset"
import environments "src:environment"
import equirect "src:environment/panorama"

// The sun in a panorama's picture is where the light comes from, however it was
// moved, and goes home with it.
@(test)
test_the_pictured_sun_follows_the_light :: proc(t: ^testing.T) {
	WIDTH, HEIGHT :: 128, 64
	pixels := make([][3]f32, WIDTH * HEIGHT, context.temp_allocator)
	for &pixel in pixels {
		pixel = 0.35
	}
	for y in 14 ..< 17 {
		for x in 78 ..< 81 {
			pixels[y * WIDTH + x] = 2000
		}
	}

	d := new(State, context.temp_allocator)
	d.content.model = new(content.Model, context.temp_allocator)
	defer delete(d.content.model.lights)
	environment, light, has_sun, err := equirect.build(pixels, WIDTH, HEIGHT, 1)
	testing.expect_value(t, err, asset.Error.None)
	testing.expect(t, has_sun, "a sun")
	d.content.panorama = Panorama_Light {
		sky = {environment, light, has_sun},
	}
	panorama := &d.content.panorama.?
	defer environments.destroy_ibl(&panorama.sky.environment)
	d.content.model.sky_sun = light

	testing.expect(t, aim(d, 0, 0), "at home")
	home := content.sun(d.content.model)
	bright := environments.seen(&panorama.sky.environment, home).x
	testing.expectf(t, bright > 20, "seen %v", bright)
	for step in ([][2]int{{70, 0}, {0, 20}, {-150, 0}, {0, -45}}) {
		testing.expect(t, aim(d, step.x, step.y), "moved")
		there := environments.seen(&panorama.sky.environment, content.sun(d.content.model)).x
		testing.expectf(t, there > 0.7 * bright, "%v: %v of %v", step, there, bright)
		left := environments.seen(&panorama.sky.environment, home).x
		testing.expectf(t, left < 1, "%v: %v left at home", step, left)
	}
	testing.expect(t, aim(d, 80, 25), "back")
	back := environments.seen(&panorama.sky.environment, home).x
	testing.expectf(t, back == bright, "%v of %v", back, bright)
}
