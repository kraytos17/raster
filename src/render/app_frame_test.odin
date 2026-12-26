package render

import "core:slice"
import "core:testing"
import "src:asset"
import envmap "src:environment"
import "src:framebuffer"
import "src:gltf"
import "src:pbr"
import "src:texture"
import "src:tiled"
import "src:vmath"

// Directions either side of x = 0 or y = 0 behind the map (z < 0) encode to
// opposite halves of one border edge. Their light must still agree.
@(test)
test_environment_is_continuous_across_the_map_border :: proc(t: ^testing.T) {
	environment, err := envmap.load(ENVIRONMENT_PATH)
	testing.expect_value(t, err, asset.Error.None)
	defer envmap.destroy_ibl(&environment)

	step :: 1e-5
	for i in 0 ..= 40 {
		across := f32(i) / 20 - 1
		pairs := [2][2]vmath.Vec3 {
			{{-step, across, -0.5}, {step, across, -0.5}},
			{{across, -step, -0.5}, {across, step, -0.5}},
		}
		for pair in pairs {
			a, b := pbr.octahedral_encode(pair[0]), pbr.octahedral_encode(pair[1])
			for light in ([]^envmap.Map{&environment.irradiance, &environment.specular}) {
				for level in 0 ..< len(light.levels) {
					near := envmap.sample(light, a.x, a.y, f32(level))
					far := envmap.sample(light, b.x, b.y, f32(level))
					difference := near - far
					testing.expectf(
						t,
						max(abs(difference.x), abs(difference.y), abs(difference.z)) < 0.002,
						"%v vs %v, level %d of %d: %v vs %v",
						pair[0],
						pair[1],
						level,
						len(light.levels),
						near,
						far,
					)
				}
			}
		}
	}
}

@(test)
test_gltf_frame_environment_lights_metal :: proc(t: ^testing.T) {
	submeshes, load_err := gltf.load("assets/models/triangle.gltf")
	testing.expect_value(t, load_err, asset.Error.None)
	defer gltf.destroy(&submeshes)
	material, material_ok := gltf.variant_material(&submeshes[0], -1)
	testing.expect(t, material_ok, "material present")
	material.factors.base_color = {1, 1, 1}
	material.factors.metallic = 1
	material.factors.perceptual_roughness = 0.5

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)
	environment, environment_err := envmap.load(ENVIRONMENT_PATH)
	testing.expect_value(t, environment_err, asset.Error.None)
	defer envmap.destroy_ibl(&environment)
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)

	camera := frame_gltf(&submeshes, f32(64) / f32(48))
	environments := [2]^envmap.Ibl{nil, &environment}
	sums: [2]f32
	depths: [2][]f32
	defer for depth in depths {
		delete(depth)
	}
	for bound, i in environments {
		fb, fb_err := framebuffer.init_ex(64, 48, true)
		testing.expect_value(t, fb_err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		_, ok := gltf_frame(
			&fb,
			{
				submeshes = &submeshes,
				white = &white,
				renderer = &renderer,
				environment = bound,
				variant_index = -1,
			},
			camera,
		)
		testing.expect(t, ok, "frame renders")
		covered := 0
		for depth, pixel in fb.depth {
			if depth != 0 {
				covered += 1
				sums[i] += fb.hdr[pixel * 3] + fb.hdr[pixel * 3 + 1] + fb.hdr[pixel * 3 + 2]
			}
		}
		testing.expect(t, covered > 0, "triangle covers pixels")
		depths[i] = slice.clone(fb.depth)
	}
	testing.expect(t, slice.equal(depths[0], depths[1]), "lighting leaves depth alone")
	testing.expectf(t, sums[1] > sums[0], "environment adds light: %v vs %v", sums[1], sums[0])
}

// A blended surface in front of a transmissive one composites over it.
@(test)
test_gltf_frame_blends_over_transmissive_surfaces :: proc(t: ^testing.T) {
	submeshes, load_err := gltf.load("assets/models/triangle.gltf")
	testing.expect_value(t, load_err, asset.Error.None)
	defer gltf.destroy(&submeshes)
	front, front_err := gltf.load("assets/models/triangle.gltf")
	testing.expect_value(t, front_err, asset.Error.None)
	camera := frame_gltf(&submeshes, f32(64) / f32(48))
	// The element moves into `submeshes`, which frees it.
	append(&submeshes, front[0])
	delete(front)

	behind, behind_ok := gltf.variant_material(&submeshes[0], -1)
	glass, glass_ok := gltf.variant_material(&submeshes[1], -1)
	testing.expect(t, behind_ok && glass_ok, "materials present")
	behind.factors.transmission = 1
	glass.factors.alpha_mode = .Blend
	glass.factors.alpha = 0.5
	glass.factors.unlit = true
	glass.factors.base_color = {1, 0, 0}
	glass.has_base_color_texture = false
	for &position in submeshes[1].mesh.positions {
		position.z += 0.1
	}

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 2), "renderer")
	defer tiled.renderer_destroy(&renderer)

	center :: 48 / 2 * 64 + 64 / 2
	alone := slice.clone_to_dynamic(submeshes[:1])
	defer delete(alone)
	colors: [2]vmath.Vec3
	scenes := [2]^[dynamic]gltf.Submesh{&alone, &submeshes}
	for scene, i in scenes {
		fb, fb_err := framebuffer.init_ex(64, 48, true)
		testing.expect_value(t, fb_err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		frame := Frame {
			submeshes     = scene,
			white         = &white,
			renderer      = &renderer,
			variant_index = -1,
		}
		_, ok := gltf_frame(&fb, frame, camera)
		testing.expect(t, ok, "frame renders")
		testing.expect(t, fb.depth[center] != 0, "the triangle covers the centre")
		colors[i] = {fb.hdr[center * 3], fb.hdr[center * 3 + 1], fb.hdr[center * 3 + 2]}
	}

	want := vmath.Vec3{0.5, 0, 0} + colors[0] * 0.5
	difference := colors[1] - want
	testing.expectf(
		t,
		max(abs(difference.x), abs(difference.y), abs(difference.z)) < 1e-3,
		"blended over transmissive: %v, want %v",
		colors[1],
		want,
	)
}
