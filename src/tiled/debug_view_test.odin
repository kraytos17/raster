package tiled

import "core:slice"
import "core:testing"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:texture"

@(private = "file")
UNTOUCHED :: u32(0xFF123456)

// Draws one triangle at depth z and returns the debug picture of it.
@(private = "file")
view_of :: proc(
	t: ^testing.T,
	view: Debug_View,
	draws: []Draw,
	loc := #caller_location,
) -> framebuffer.Framebuffer {
	fb, err := framebuffer.init(64, 64)
	testing.expect_value(t, err, framebuffer.Error.None, loc = loc)
	slice.fill(fb.color, UNTOUCHED)
	state: State
	testing.expect(t, state_init(&state, 2), "state init", loc = loc)
	defer state_destroy(&state)
	cam := camera.Camera {
		position = {0, 0, 3},
	}
	testing.expect(t, draw_debug(&fb, draws, cam, &state, view), "debug draw", loc = loc)
	return fb
}

@(private = "file")
CENTER :: 32 * 64 + 32

@(test)
test_debug_views_show_the_surface_property :: proc(t: ^testing.T) {
	mesh := triangle_mesh()
	defer meshes.destroy(&mesh)
	red, red_err := texture.init(1, 1, []u32{0xFFFF0000}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, red_err, texture.Error.None)
	defer texture.destroy(&red)
	half, half_err := texture.init(1, 1, []u32{0xFF008040}, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, half_err, texture.Error.None)
	defer texture.destroy(&half)
	material := pbr.material_default()
	material.metallic = 1
	material.perceptual_roughness = 1
	draws := [1]Draw {
		{
			mesh = &mesh,
			textures = { slots = #partial {.Base_Color = &red, .Metallic_Roughness = &half} },
			material = material,
		},
	}

	// A flat normal faces +z; roughness is the map's green, metalness its blue.
	cases := [?]struct {
		view: Debug_View,
		want: u32,
	}{{.Albedo, 0xFFFF0000}, {.Normals, 0xFF8080FF}, {.Roughness_Metal, 0xFF0D8040}}
	for c in cases {
		fb := view_of(t, c.view, draws[:])
		defer framebuffer.destroy(&fb)
		testing.expectf(
			t,
			fb.color[CENTER] == c.want,
			"%v: %08x, want %08x",
			c.view,
			fb.color[CENTER],
			c.want,
		)
		// Exactly the pixels with a surface are written.
		for depth, i in fb.depth {
			testing.expectf(
				t,
				(depth != 0) == (fb.color[i] != UNTOUCHED),
				"%v pixel %d: depth %v, color %08x",
				c.view,
				i,
				depth,
				fb.color[i],
			)
		}
	}

	wire := view_of(t, .Wireframe, draws[:])
	defer framebuffer.destroy(&wire)
	// Green along the middle row: brightest where it crosses the two edges.
	row := wire.color[CENTER - 32:][:64]
	brightest: u32
	for pixel in row {
		if pixel != UNTOUCHED {
			brightest = max(brightest, pixel >> 8 & 0xFF)
		}
	}
	inside := wire.color[CENTER] >> 8 & 0xFF
	testing.expectf(t, brightest > inside + 80, "edge %d, inside %d", brightest, inside)
}

@(test)
test_debug_depth_view_is_brighter_when_nearer :: proc(t: ^testing.T) {
	near := triangle_mesh(0.5, -0.4, 0.5)
	far := triangle_mesh(-1, 0.6, 0.7)
	defer meshes.destroy(&near)
	defer meshes.destroy(&far)
	draws := [2]Draw {
		{mesh = &near, material = pbr.material_default()},
		{mesh = &far, material = pbr.material_default()},
	}
	white, err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, err, texture.Error.None)
	defer texture.destroy(&white)
	for &draw in draws {
		draw.textures.slots[.Base_Color] = &white
	}

	fb := view_of(t, .Depth, draws[:])
	defer framebuffer.destroy(&fb)
	left, right := fb.color[32 * 64 + 22] & 0xFF, fb.color[32 * 64 + 45] & 0xFF
	testing.expectf(t, left > right + 100, "near %d, far %d", left, right)
}
