package render

import "core:slice"
import "core:testing"
import "src:assets"
import "src:assets/gltf"
import "src:memory"
import "src:memory/texture"
import "src:pbr"
import "src:render/tiled"
import "src:vmath"

// Directions either side of x = 0 or y = 0 behind the map (z < 0) encode to
// opposite halves of one border edge. Their light must still agree.
@(test)
test_environment_is_continuous_across_the_map_border :: proc(t: ^testing.T) {
	environment, err := assets.load_ibl_environment(ENVIRONMENT_PATH)
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer assets.ibl_environment_destroy(&environment)

	step :: 1e-5
	for i in 0 ..= 40 {
		across := f32(i) / 20 - 1
		pairs := [2][2]vmath.Vec3 {
			{{-step, across, -0.5}, {step, across, -0.5}},
			{{across, -step, -0.5}, {across, step, -0.5}},
		}
		for pair in pairs {
			a, b := pbr.octahedral_encode(pair[0]), pbr.octahedral_encode(pair[1])
			for light in ([]^texture.Environment_Map{&environment.irradiance, &environment.specular}) {
				for level in 0 ..< len(light.levels) {
					near := texture.sample_environment(light, a.x, a.y, f32(level))
					far := texture.sample_environment(light, b.x, b.y, f32(level))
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
	testing.expect_value(t, load_err, assets.Asset_Error.None)
	defer gltf.destroy_submeshes(&submeshes)
	material, material_ok := gltf.submesh_variant_material(&submeshes[0], -1)
	testing.expect(t, material_ok, "material present")
	material.factors.base_color = {1, 1, 1}
	material.factors.metallic = 1
	material.factors.perceptual_roughness = 0.5

	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)
	environment, environment_err := assets.load_ibl_environment(ENVIRONMENT_PATH)
	testing.expect_value(t, environment_err, assets.Asset_Error.None)
	defer assets.ibl_environment_destroy(&environment)
	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 2), "renderer")
	defer tiled.tile_renderer_destroy(&renderer)

	camera := gltf_scene_framed_camera(&submeshes, f32(64) / f32(48))
	environments := [2]^assets.Ibl_Environment{nil, &environment}
	sums: [2]f32
	depths: [2][]f32
	defer for depth in depths {
		delete(depth)
	}
	for bound, i in environments {
		fb, fb_err := memory.framebuffer_init_ex(64, 48, true)
		testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
		defer memory.framebuffer_destroy(&fb)
		_, ok := render_gltf_frame(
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
