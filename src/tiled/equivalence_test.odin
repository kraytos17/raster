package tiled

import "core:mem"
import "core:slice"
import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import "src:texture"

@(private = "file")
CAMERA :: camera.Camera {
	position = {0, 0, 3.5},
}

// Four screen-filling quads, nearest first, so that Hi-Z has layers to reject.
@(private = "file")
layered_quads :: proc() -> (mesh: meshes.Mesh) {
	for z in ([4]f32{0, -0.5, -1, -1.5}) {
		append_quad(&mesh, {-1.5, -1.5}, {1.5, 1.5}, z)
	}
	return
}

// Deferred shading and Hi-Z are optimisations: neither changes a bit of color,
// depth or HDR, including on tiles cut off by the frame edge.
@(test)
test_deferred_and_hiz_match_the_forward_reference :: proc(t: ^testing.T) {
	mesh := layered_quads()
	defer meshes.destroy(&mesh)
	texels: [16]u32
	for &texel, i in texels {
		texel = 0xFF000000 | u32(i * 0x0D0907 + 0x402010)
	}
	base, base_err := texture.init(4, 4, texels[:], .Tiled_4x4, .Srgb)
	testing.expect_value(t, base_err, texture.Error.None)
	defer texture.destroy(&base)
	data, data_err := texture.init(4, 4, texels[:], .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, data_err, texture.Error.None)
	defer texture.destroy(&data)

	cases := [?]struct {
		size:    int,
		shading: shade.Shading,
		hdr:     bool,
	}{{32, .Diffuse, false}, {20, .Diffuse, false}, {32, .Pbr, false}, {33, .Pbr, true}}
	for c in cases {
		textures := Pbr_Scene_Textures { slots = #partial {.Base_Color = &base, .Metallic_Roughness = &data, .Normal = &data} }
		reference: framebuffer.Framebuffer
		defer framebuffer.destroy(&reference)
		for mode in ([][2]bool{{false, false}, {true, false}, {false, true}, {true, true}}) {
			deferred, hiz := mode.x, mode.y
			state: State
			testing.expect(t, state_init(&state, 2), "state init")
			defer state_destroy(&state)
			state.use_deferred_shading = deferred
			state.use_hierarchical_z = hiz
			fb, err := framebuffer.init_ex(c.size, c.size, c.hdr)
			testing.expect_value(t, err, framebuffer.Error.None)
			stats: shade.Stats
			ok := draw_mesh(
				&fb,
				{&mesh, textures, pbr.material_default(), nil},
				CAMERA,
				&state,
				{c.shading, true, true, 0, 0, &stats},
			)
			testing.expect(t, ok, "render")
			testing.expectf(
				t,
				(stats.hiz_culled_camera_submissions > 0) == hiz,
				"%v hiz %v: %d culled",
				c,
				hiz,
				stats.hiz_culled_camera_submissions,
			)
			if !deferred && !hiz {
				reference = fb
				continue
			}
			defer framebuffer.destroy(&fb)
			testing.expectf(t, slice.equal(fb.color, reference.color), "%v %v: color", c, mode)
			testing.expectf(t, slice.equal(fb.depth, reference.depth), "%v %v: depth", c, mode)
			testing.expectf(t, slice.equal(fb.hdr, reference.hdr), "%v %v: hdr", c, mode)
		}
	}
}

// A warmed renderer repeats a whole frame, shadow and draw, without allocating.
@(test)
test_repeated_render_allocates_nothing :: proc(t: ^testing.T) {
	white, white_err := texture.init(1, 1, []u32{0xFF336699}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)
	mesh := triangle_mesh()
	defer meshes.destroy(&mesh)
	textures := Pbr_Scene_Textures { slots = #partial {.Base_Color = &white} }

	backing := context.allocator
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, backing)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	renderer: Renderer
	testing.expect(t, renderer_init(&renderer, 4, allocator), "renderer init")
	defer renderer_destroy(&renderer)
	fb, fb_err := framebuffer.init(64, 64)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	context.allocator = allocator
	render :: proc(
		t: ^testing.T,
		fb: ^framebuffer.Framebuffer,
		mesh: ^meshes.Mesh,
		textures: ^Pbr_Scene_Textures,
		renderer: ^Renderer,
	) {
		ok := draw_mesh(
			fb,
			{mesh, textures^, pbr.material_default(), nil},
			CAMERA,
			&renderer.state,
			{.Pbr, true, true, 0, 0, nil},
		)
		testing.expect(t, ok, "render")
	}
	render(t, &fb, &mesh, &textures, &renderer)
	allocations := tracker.total_allocation_count
	render(t, &fb, &mesh, &textures, &renderer)
	context.allocator = backing
	testing.expect_value(t, tracker.total_allocation_count, allocations)
}
