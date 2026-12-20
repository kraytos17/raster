package render

import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:vmath"

@(private = "file")
make_deferred_test_mesh :: proc(allocator := context.allocator) -> assets.Mesh {
	mesh := assets.Mesh {
		positions = make([dynamic]vmath.Vec3f, 0, allocator),
		normals   = make([dynamic]vmath.Vec3f, 0, allocator),
		uvs       = make([dynamic]vmath.Vec2f, 0, allocator),
		tangents  = make([dynamic]vmath.Vec4f, 0, allocator),
		indices   = make([dynamic]u32, 0, allocator),
	}
	layers := [4]f32{0, -0.5, -1, -1.5}
	for z in layers {
		base := u32(len(mesh.positions))
		append(
			&mesh.positions,
			vmath.Vec3f{-1.5, -1.5, z},
			vmath.Vec3f{1.5, -1.5, z},
			vmath.Vec3f{1.5, 1.5, z},
			vmath.Vec3f{-1.5, 1.5, z},
		)
		append(
			&mesh.normals,
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
			vmath.Vec3f{0, 0, 1},
		)
		append(
			&mesh.uvs,
			vmath.Vec2f{0, 0},
			vmath.Vec2f{1, 0},
			vmath.Vec2f{1, 1},
			vmath.Vec2f{0, 1},
		)
		append(
			&mesh.tangents,
			vmath.Vec4f{1, 0, 0, 1},
			vmath.Vec4f{1, 0, 0, 1},
			vmath.Vec4f{1, 0, 0, 1},
			vmath.Vec4f{1, 0, 0, 1},
		)
		append(&mesh.indices, base, base + 1, base + 2, base, base + 2, base + 3)
	}
	return mesh
}

@(private = "file")
render_deferred_case :: proc(
	t: ^testing.T,
	width, height: int,
	mesh: ^assets.Mesh,
	textures: ^Pbr_Scene_Textures,
	shading: Floor_Shading,
	deferred, hiz, hdr: bool,
) -> memory.Framebuffer {
	fb, fb_err := memory.framebuffer_init_ex(width, height, hdr)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	renderer.state.use_deferred_shading = deferred
	renderer.state.use_hierarchical_z = hiz

	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}
	testing.expect(
		t,
		render_scene_tiled(&fb, mesh, textures, {}, camera, &renderer.state, true, shading),
		"tiled render succeeds",
	)
	if hdr {
		memory.present_tonemap(&fb)
	}
	return fb
}

@(private = "file")
expect_frames_identical :: proc(t: ^testing.T, a, b: ^memory.Framebuffer) {
	testing.expect(t, slice.equal(a.color, b.color), "color is exact")
	testing.expect(t, slice.equal(a.depth, b.depth), "depth is exact")
}

@(test)
test_tiled_deferred_diffuse_matches_forward :: proc(t: ^testing.T) {
	mesh := make_deferred_test_mesh()
	defer assets.mesh_destroy(&mesh)
	texture, texture_err := memory.texture_init(
		4,
		4,
		[]u32 {
			0xFFC08040,
			0xFF804020,
			0xFF4080C0,
			0xFF20C080,
			0xFFC04080,
			0xFF804060,
			0xFF4060A0,
			0xFF2080C0,
			0xFFA08040,
			0xFF608040,
			0xFF405080,
			0xFF206080,
			0xFF806040,
			0xFF406040,
			0xFF204070,
			0xFF104050,
		},
		.Tiled_4x4,
		.Srgb,
	)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	forward := render_deferred_case(t, 32, 32, &mesh, &textures, .Diffuse, false, false, false)
	defer memory.framebuffer_destroy(&forward)
	deferred := render_deferred_case(t, 32, 32, &mesh, &textures, .Diffuse, true, false, false)
	defer memory.framebuffer_destroy(&deferred)
	expect_frames_identical(t, &forward, &deferred)
}

@(test)
test_tiled_deferred_pbr_matches_forward :: proc(t: ^testing.T) {
	mesh := make_deferred_test_mesh()
	defer assets.mesh_destroy(&mesh)
	base, base_err := memory.texture_init(
		4,
		4,
		[]u32 {
			0xFFC08040,
			0xFF804020,
			0xFF4080C0,
			0xFF20C080,
			0xFFC04080,
			0xFF804060,
			0xFF4060A0,
			0xFF2080C0,
			0xFFA08040,
			0xFF608040,
			0xFF405080,
			0xFF206080,
			0xFF806040,
			0xFF406040,
			0xFF204070,
			0xFF104050,
		},
		.Tiled_4x4,
		.Srgb,
	)
	testing.expect_value(t, base_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&base)
	mr, mr_err := memory.texture_init(
		4,
		4,
		[]u32 {
			0xFF404040,
			0xFF606060,
			0xFF808080,
			0xFFA0A0A0,
			0xFF505050,
			0xFF707070,
			0xFF909090,
			0xFFB0B0B0,
			0xFF606060,
			0xFF808080,
			0xFFA0A0A0,
			0xFFC0C0C0,
			0xFF707070,
			0xFF909090,
			0xFFB0B0B0,
			0xFFD0D0D0,
		},
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, mr_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&mr)
	normal, normal_err := memory.texture_init(1, 1, []u32{0xFF8080FF}, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, normal_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&normal)
	textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &mr,
		normal_map         = &normal,
	}

	forward := render_deferred_case(t, 32, 32, &mesh, &textures, .Pbr, false, true, false)
	defer memory.framebuffer_destroy(&forward)
	deferred := render_deferred_case(t, 32, 32, &mesh, &textures, .Pbr, true, true, false)
	defer memory.framebuffer_destroy(&deferred)
	expect_frames_identical(t, &forward, &deferred)
}

@(test)
test_tiled_deferred_partial_edge_tiles_match_forward :: proc(t: ^testing.T) {
	mesh := make_deferred_test_mesh()
	defer assets.mesh_destroy(&mesh)
	texture, texture_err := memory.texture_init(1, 1, []u32{0xFFC08040}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	forward := render_deferred_case(t, 20, 20, &mesh, &textures, .Diffuse, false, false, false)
	defer memory.framebuffer_destroy(&forward)
	deferred := render_deferred_case(t, 20, 20, &mesh, &textures, .Diffuse, true, false, false)
	defer memory.framebuffer_destroy(&deferred)
	expect_frames_identical(t, &forward, &deferred)
}

@(test)
test_tiled_hdr_matches_forward_deferred :: proc(t: ^testing.T) {
	mesh := make_deferred_test_mesh()
	defer assets.mesh_destroy(&mesh)
	base, base_err := memory.texture_init(
		4,
		4,
		[]u32 {
			0xFFC08040,
			0xFF804020,
			0xFF4080C0,
			0xFF20C080,
			0xFFC04080,
			0xFF804060,
			0xFF4060A0,
			0xFF2080C0,
			0xFFA08040,
			0xFF608040,
			0xFF405080,
			0xFF206080,
			0xFF806040,
			0xFF406040,
			0xFF204070,
			0xFF104050,
		},
		.Tiled_4x4,
		.Srgb,
	)
	testing.expect_value(t, base_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&base)
	mr, mr_err := memory.texture_init(
		4,
		4,
		[]u32 {
			0xFF404040,
			0xFF606060,
			0xFF808080,
			0xFFA0A0A0,
			0xFF505050,
			0xFF707070,
			0xFF909090,
			0xFFB0B0B0,
			0xFF606060,
			0xFF808080,
			0xFFA0A0A0,
			0xFFC0C0C0,
			0xFF707070,
			0xFF909090,
			0xFFB0B0B0,
			0xFFD0D0D0,
		},
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, mr_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&mr)
	normal, normal_err := memory.texture_init(1, 1, []u32{0xFF8080FF}, .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, normal_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&normal)
	textures := Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &mr,
		normal_map         = &normal,
	}

	forward_hdr := render_deferred_case(t, 32, 32, &mesh, &textures, .Pbr, false, true, true)
	defer memory.framebuffer_destroy(&forward_hdr)
	deferred_hdr := render_deferred_case(t, 32, 32, &mesh, &textures, .Pbr, true, true, true)
	defer memory.framebuffer_destroy(&deferred_hdr)
	expect_frames_identical(t, &forward_hdr, &deferred_hdr)

	plain := render_deferred_case(t, 32, 32, &mesh, &textures, .Pbr, false, true, false)
	defer memory.framebuffer_destroy(&plain)
	testing.expect(t, !slice.equal(plain.color, forward_hdr.color), "HDR path changes output")
}

@(private = "file")
make_shadow_quad :: proc(center: vmath.Vec3f, half_w, half_h: f32) -> assets.Mesh {
	mesh := assets.Mesh {
		positions = make([dynamic]vmath.Vec3f, 0, context.allocator),
		normals   = make([dynamic]vmath.Vec3f, 0, context.allocator),
		uvs       = make([dynamic]vmath.Vec2f, 0, context.allocator),
		tangents  = make([dynamic]vmath.Vec4f, 0, context.allocator),
		indices   = make([dynamic]u32, 0, context.allocator),
	}
	append(
		&mesh.positions,
		center + {-half_w, -half_h, 0},
		center + {half_w, -half_h, 0},
		center + {half_w, half_h, 0},
		center + {-half_w, half_h, 0},
	)
	append(
		&mesh.normals,
		vmath.Vec3f{0, 0, 1},
		vmath.Vec3f{0, 0, 1},
		vmath.Vec3f{0, 0, 1},
		vmath.Vec3f{0, 0, 1},
	)
	append(&mesh.uvs, vmath.Vec2f{0, 0}, vmath.Vec2f{1, 0}, vmath.Vec2f{1, 1}, vmath.Vec2f{0, 1})
	append(
		&mesh.tangents,
		vmath.Vec4f{1, 0, 0, 1},
		vmath.Vec4f{1, 0, 0, 1},
		vmath.Vec4f{1, 0, 0, 1},
		vmath.Vec4f{1, 0, 0, 1},
	)
	append(&mesh.indices, 0, 1, 2, 0, 2, 3)
	return mesh
}

@(test)
test_tiled_shadow_map_multi_occludes_across_submeshes :: proc(t: ^testing.T) {
	receiver := make_shadow_quad({0, 0, 0}, 1.5, 1.5)
	defer assets.mesh_destroy(&receiver)
	occluder := make_shadow_quad({0.5, 0.75, 1.0}, 0.5, 0.5)
	defer assets.mesh_destroy(&occluder)

	texture, texture_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	renderer.state.use_deferred_shading = false
	renderer.state.use_hierarchical_z = false

	fb, fb_err := memory.framebuffer_init(32, 32)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	darkest_red_near :: proc(fb: ^memory.Framebuffer) -> int {
		darkest := 256
		for py in 16 ..< 21 {
			for px in 17 ..< 22 {
				red := int((fb.color[py * fb.width + px] >> 16) & 0xFF)
				darkest = min(darkest, red)
			}
		}
		return darkest
	}

	// Receiver alone: its shadow map contains only itself.
	testing.expect(
		t,
		render_scene_tiled(&fb, &receiver, &textures, {}, camera, &renderer.state, true, .Diffuse),
		"receiver-only render succeeds",
	)
	lit_red := darkest_red_near(&fb)

	// Occluder pre-rendered into the shared map, then receiver shaded
	// against it: the sample neighborhood must go darker (shadowed).
	subs := make([dynamic]assets.Gltf_Submesh, 0, context.allocator)
	defer delete(subs)
	append(&subs, assets.Gltf_Submesh{mesh = occluder})
	append(&subs, assets.Gltf_Submesh{mesh = receiver})
	testing.expect(
		t,
		render_shadow_map_tiled_multi(&renderer.state, scene_light_view_projection(), &subs),
		"multi shadow render succeeds",
	)
	testing.expect(
		t,
		render_scene_tiled(
			&fb,
			&receiver,
			&textures,
			{},
			camera,
			&renderer.state,
			true,
			.Diffuse,
			nil,
			nil,
			{},
			true,
			true,
		),
		"pre-rendered receiver render succeeds",
	)
	shadowed_red := darkest_red_near(&fb)
	testing.expect(t, shadowed_red < lit_red, "occluder submesh shadows the receiver")
}

@(test)
test_tiled_shadow_map_refresh_picks_up_moved_geometry :: proc(t: ^testing.T) {
	receiver := make_shadow_quad({0, 0, 0}, 1.5, 1.5)
	defer assets.mesh_destroy(&receiver)
	occluder := make_shadow_quad({0.5, 5, 1.0}, 0.5, 0.5)
	defer assets.mesh_destroy(&occluder)

	texture, texture_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	renderer.state.use_deferred_shading = false
	renderer.state.use_hierarchical_z = false

	fb, fb_err := memory.framebuffer_init(32, 32)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)

	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	darkest_red_near :: proc(fb: ^memory.Framebuffer) -> int {
		darkest := 256
		for py in 16 ..< 21 {
			for px in 17 ..< 22 {
				red := int((fb.color[py * fb.width + px] >> 16) & 0xFF)
				darkest = min(darkest, red)
			}
		}
		return darkest
	}

	subs := make([dynamic]assets.Gltf_Submesh, 0, context.allocator)
	defer delete(subs)
	append(&subs, assets.Gltf_Submesh{mesh = occluder})
	append(&subs, assets.Gltf_Submesh{mesh = receiver})

	render_receiver :: proc(
		t: ^testing.T,
		fb: ^memory.Framebuffer,
		receiver: ^assets.Mesh,
		textures: ^Pbr_Scene_Textures,
		camera: FREE_LOOK_CAMERA,
		state: ^Tile_Render_State,
	) {
		testing.expect(
			t,
			render_scene_tiled(
				fb,
				receiver,
				textures,
				{},
				camera,
				state,
				true,
				.Diffuse,
				nil,
				nil,
				{},
				true,
				true,
			),
			"receiver render succeeds",
		)
	}

	testing.expect(
		t,
		render_shadow_map_tiled_multi(&renderer.state, scene_light_view_projection(), &subs),
		"initial multi shadow render succeeds",
	)
	render_receiver(t, &fb, &receiver, &textures, camera, &renderer.state)
	lit_red := darkest_red_near(&fb)

	// Simulate a re-skin: move the occluder into the sun path.
	for &p in occluder.positions {
		p.y -= 4.25
	}

	testing.expect(
		t,
		render_shadow_map_tiled_multi(&renderer.state, scene_light_view_projection(), &subs),
		"refreshed multi shadow render succeeds",
	)
	render_receiver(t, &fb, &receiver, &textures, camera, &renderer.state)
	refreshed_red := darkest_red_near(&fb)
	testing.expect(t, refreshed_red < lit_red, "refreshed shadow map picks up moved occluder")
}

@(test)
test_tiled_shadow_map_multi_double_sided_occluder :: proc(t: ^testing.T) {
	receiver := make_shadow_quad({0, 0, 0}, 1.5, 1.5)
	defer assets.mesh_destroy(&receiver)
	occluder := make_shadow_quad({0.5, 0.75, 1.0}, 0.5, 0.5)
	defer assets.mesh_destroy(&occluder)
	// Back-facing winding only.
	occluder.indices[0] = 0
	occluder.indices[1] = 2
	occluder.indices[2] = 1
	occluder.indices[3] = 2
	occluder.indices[4] = 1
	occluder.indices[5] = 3

	texture, texture_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	testing.expect_value(t, texture_err, memory.Texture_Error.None)
	defer memory.texture_destroy(&texture)
	textures := Pbr_Scene_Textures {
		base = &texture,
	}

	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 2))
	defer tile_renderer_destroy(&renderer)
	renderer.state.use_deferred_shading = false
	renderer.state.use_hierarchical_z = false

	fb, fb_err := memory.framebuffer_init(32, 32)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	camera := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}

	darkest_red_near :: proc(fb: ^memory.Framebuffer) -> int {
		darkest := 256
		for py in 16 ..< 21 {
			for px in 17 ..< 22 {
				red := int((fb.color[py * fb.width + px] >> 16) & 0xFF)
				darkest = min(darkest, red)
			}
		}
		return darkest
	}

	measure :: proc(
		t: ^testing.T,
		fb: ^memory.Framebuffer,
		occluder, receiver: ^assets.Mesh,
		textures: ^Pbr_Scene_Textures,
		camera: FREE_LOOK_CAMERA,
		renderer: ^Tile_Renderer,
		double_sided: bool,
	) -> int {
		subs := make([dynamic]assets.Gltf_Submesh, 0, context.allocator)
		defer delete(subs)
		append(
			&subs,
			assets.Gltf_Submesh {
				mesh = occluder^,
				material = assets.Loaded_Pbr_Material {
					factors = pbr.Material{double_sided = double_sided},
				},
			},
		)
		append(&subs, assets.Gltf_Submesh{mesh = receiver^})
		testing.expect(
			t,
			render_shadow_map_tiled_multi(&renderer.state, scene_light_view_projection(), &subs),
			"multi shadow render succeeds",
		)
		testing.expect(
			t,
			render_scene_tiled(
				fb,
				receiver,
				textures,
				{},
				camera,
				&renderer.state,
				true,
				.Diffuse,
				nil,
				nil,
				{},
				true,
				true,
			),
			"receiver render succeeds",
		)
		return darkest_red_near(fb)
	}

	ds_red := measure(t, &fb, &occluder, &receiver, &textures, camera, &renderer, true)
	ss_red := measure(t, &fb, &occluder, &receiver, &textures, camera, &renderer, false)
	testing.expect(t, ds_red < ss_red, "double-sided occluder casts shadow in tiled multi")
}
