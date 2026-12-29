package tiled

import "core:slice"
import "core:testing"
import "src:camera"
import "src:framebuffer"
import "src:gltf"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:vmath"

@(test)
test_shadow_pass_writes_reverse_z_depth_and_clears_the_last_map :: proc(t: ^testing.T) {
	// Orthographic reverse-Z (n=2, f=4): view z = -2 maps to depth 1, and z = -4
	// to depth 0, which fails the strict test against the cleared map.
	light := vmath.ortho_reverse_z(-1, 1, -1, 1, 2, 4)
	near := triangle_mesh(-2, 0, 0.5)
	defer meshes.destroy(&near)
	beyond := triangle_mesh(-4, 0, 0.5)
	defer meshes.destroy(&beyond)
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	testing.expect(t, render_shadow_map(&shadow, light, &near, &prepared), "shadow pass")
	covered := 0
	for value in shadow.depth {
		if value != 0 {
			testing.expect_value(t, value, f32(1))
			covered += 1
		}
	}
	testing.expect(t, covered > 0, "triangle covers texels")

	testing.expect(t, render_shadow_map(&shadow, light, &beyond, &prepared), "shadow pass")
	testing.expect(t, slice.all_of(shadow.depth, f32(0)), "the map keeps old or far depth")
}

// The tiled depth-only pass writes the serial pass's map for inside, clipped and
// back-facing triangles, at any worker count and over a previous map.
@(test)
test_tiled_shadow_map_matches_serial :: proc(t: ^testing.T) {
	mesh := triangle_mesh(0, 0, 0.4)
	defer meshes.destroy(&mesh)
	far := f32(shadows.HALF_EXTENT) * 3
	append(
		&mesh.positions,
		vmath.Vec3{-far, -far, -0.5},
		vmath.Vec3{far, -far, -0.5},
		vmath.Vec3{0, far, -0.5},
		vmath.Vec3{0.5, 0.5, 0.5},
		vmath.Vec3{0.7, 0.9, 0.5},
		vmath.Vec3{0.9, 0.5, 0.5},
	)
	for _ in 0 ..< 6 {
		append(&mesh.normals, vmath.Vec3{0, 0, 1})
		append(&mesh.uvs, vmath.Vec2{})
	}
	append(&mesh.indices, 3, 4, 5, 6, 7, 8)

	light := shadows.light_view_projection()
	serial := shadows.init()
	defer shadows.destroy(&serial)
	tiled_map := shadows.init()
	defer shadows.destroy(&tiled_map)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	for workers in ([]int{1, 4}) {
		state: State
		testing.expect(t, state_init(&state, workers), "state init")
		defer state_destroy(&state)
		for double_sided in ([]bool{true, false}) {
			testing.expect(
				t,
				render_shadow_map(&serial, light, &mesh, &prepared, double_sided = double_sided),
				"serial pass",
			)
			testing.expect(
				t,
				shadow_map(&tiled_map, light, &mesh, &state, double_sided = double_sided),
				"tiled pass",
			)
			testing.expectf(
				t,
				slice.equal(serial.depth, tiled_map.depth),
				"%d workers, double sided %v: maps differ",
				workers,
				double_sided,
			)
			testing.expect(t, !slice.all_of(serial.depth, f32(0)), "triangles cover texels")
		}
	}
}

// Darkest red in a patch of the receiver behind the occluder.
@(private = "file")
patch_red :: proc(fb: framebuffer.Framebuffer) -> (darkest: u32) {
	darkest = 255
	for y in 16 ..< 21 {
		for x in 17 ..< 22 {
			darkest = min(darkest, fb.color[y * fb.width + x] >> 16 & 0xFF)
		}
	}
	return
}

// A shadow map rendered from all submeshes lets one shade another, follows
// geometry that has moved, and keeps back faces only for double-sided casters.
@(test)
test_submesh_shadow_map_casts_between_parts :: proc(t: ^testing.T) {
	receiver, occluder: meshes.Mesh
	defer meshes.destroy(&receiver)
	defer meshes.destroy(&occluder)
	append_quad(&receiver, {-1.5, -1.5}, {1.5, 1.5}, 0)
	append_quad(&occluder, {0, 0.25}, {1, 1.25}, 1)
	white, white_err := texture.init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, white_err, texture.Error.None)
	defer texture.destroy(&white)
	textures := Pbr_Scene_Textures { slots = #partial {.Base_Color = &white} }
	state: State
	testing.expect(t, state_init(&state, 2), "state init")
	defer state_destroy(&state)
	fb, fb_err := framebuffer.init(32, 32)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	submeshes: [dynamic]gltf.Submesh
	defer delete(submeshes)
	append(&submeshes, gltf.Submesh{mesh = occluder}, gltf.Submesh{mesh = receiver})

	shade_receiver :: proc(
		t: ^testing.T,
		fb: ^framebuffer.Framebuffer,
		receiver: ^meshes.Mesh,
		textures: ^Pbr_Scene_Textures,
		state: ^State,
		submeshes: ^[dynamic]gltf.Submesh,
	) -> u32 {
		cam := camera.Camera {
			position = {0, 0, 3.5},
		}
		light := shadows.light_view_projection()
		// A soft map rendered earlier must not stay in use.
		testing.expect(t, soft_shadow_map(state, {}, nil), "soft map")
		testing.expect(t, shadow_map_draws(state, light, submesh_casters(submeshes)), "shadow map")
		ok := draw_mesh(
			fb,
			{receiver, textures^, {}, nil},
			cam,
			state,
			{.Diffuse, true, true, 0, 0, nil},
			true,
		)
		testing.expect(t, ok, "render")
		return patch_red(fb^)
	}

	shadowed := shade_receiver(t, &fb, &receiver, &textures, &state, &submeshes)

	// Moved out of the sun's way, the same parts leave the patch lit.
	for &position in occluder.positions {
		position.y += 4
	}
	lit := shade_receiver(t, &fb, &receiver, &textures, &state, &submeshes)
	testing.expectf(t, shadowed < lit, "shadowed %d, lit %d", shadowed, lit)

	for &position in occluder.positions {
		position.y -= 4
	}
	// Turn the occluder away from the sun.
	for i := 0; i < len(occluder.indices); i += 3 {
		slice.swap(occluder.indices[i:i + 3], 1, 2)
	}
	single := shade_receiver(t, &fb, &receiver, &textures, &state, &submeshes)
	testing.expect_value(t, single, lit)
	submeshes[0].material.factors.double_sided = true
	double := shade_receiver(t, &fb, &receiver, &textures, &state, &submeshes)
	testing.expect_value(t, double, shadowed)
}

// Which submeshes cast, and where alpha cuts holes in what they cast.
@(test)
test_submesh_casters_follow_variant_and_alpha :: proc(t: ^testing.T) {
	cases := [?]struct {
		name:     string,
		mode:     pbr.Alpha_Mode,
		alpha:    f32,
		textured: bool,
		casts:    bool,
		cutoff:   f32, // of the cutout, 0 = solid
	} {
		{"opaque ignores alpha", .Opaque, 0, false, true, 0},
		{"opaque ignores its texture's alpha", .Opaque, 1, true, true, 0},
		{"textured mask", .Mask, 1, true, true, 0.3},
		{"solid mask", .Mask, 0.4, false, true, 0},
		{"faint mask", .Mask, 0.2, false, false, 0},
		{"textured blend", .Blend, 1, true, true, 0.5},
		{"half blend", .Blend, 0.5, false, true, 0},
		{"faint blend", .Blend, 0.4, false, false, 0},
	}
	for c in cases {
		submeshes: [dynamic]gltf.Submesh
		defer delete(submeshes)
		sub: gltf.Submesh
		sub.material.factors.alpha_mode = c.mode
		sub.material.factors.alpha = c.alpha
		sub.material.factors.alpha_cutoff = 0.3
		if c.textured {
			sub.material.present += {.Base_Color}
		} else {
			sub.material.present -= {.Base_Color}
		}
		append(&submeshes, sub)
		casters := submesh_casters(&submeshes)
		testing.expectf(t, (len(casters) == 1) == c.casts, "%s: %d", c.name, len(casters))
		if len(casters) == 1 {
			testing.expectf(
				t,
				casters[0].cutout.cutoff == c.cutoff,
				"%s: cutoff %v",
				c.name,
				casters[0].cutout.cutoff,
			)
		}
	}

	// A submesh the chosen variant does not draw casts nothing.
	submeshes: [dynamic]gltf.Submesh
	defer delete(submeshes)
	append(&submeshes, gltf.Submesh{})
	testing.expect_value(t, len(submesh_casters(&submeshes, 0)), 0)
}
