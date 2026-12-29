package render

import "core:slice"
import "core:testing"
import "src:asset"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:pbr"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"
import "src:vmath"

PBR_ANCHOR_CAMERA :: camera.Camera {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

// Looks down at the origin from where the shadow fixture's occluder is out of view.
face_camera :: proc() -> camera.Camera {
	return {position = {0, 3, 4}, pitch = -0.6435011} // -atan(3/4)
}

make_test_triangle :: proc(normal: vmath.Vec3, double_sided_winding := true) -> meshes.Mesh {
	mesh: meshes.Mesh
	append(&mesh.positions, vmath.Vec3{-1, -1, 0}, vmath.Vec3{1, -1, 0}, vmath.Vec3{0, 1, 0})
	append(&mesh.normals, normal, normal, normal)
	append(&mesh.uvs, vmath.Vec2{0.5, 0.5}, vmath.Vec2{0.5, 0.5}, vmath.Vec2{0.5, 0.5})
	append(&mesh.indices, 0, 1, 2)
	if double_sided_winding {
		append(&mesh.indices, 0, 2, 1)
	}
	return mesh
}

// A receiver triangle and, behind the camera, an occluder square facing the sun.
// The occluder has both windings; its triangles start at index 6.
make_test_shadow_scene :: proc() -> meshes.Mesh {
	sun := vmath.Vec3{0, 0.6, 0.8}
	center := vmath.Vec3{0, 3, 4}
	side := vmath.normalize(vmath.cross(sun, vmath.Vec3{0, 1, 0}))
	up := vmath.normalize(vmath.cross(sun, side))
	mesh := make_test_triangle(sun)
	for corner in ([4][2]f32{{-3, -3}, {3, -3}, {3, 3}, {-3, 3}}) {
		append(&mesh.positions, center + side * corner.x + up * corner.y)
		append(&mesh.normals, sun)
		append(&mesh.uvs, vmath.Vec2{0.5, 0.5})
	}
	append(&mesh.indices, 3, 4, 5, 3, 5, 6, 3, 5, 4, 3, 6, 5)
	return mesh
}

load_sphere :: proc(t: ^testing.T) -> meshes.Mesh {
	mesh, err := meshes.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, err, asset.Error.None)
	return mesh
}

make_solid_texture :: proc(
	t: ^testing.T,
	pixel: u32,
	space: texture.Color_Space = .Srgb,
) -> texture.Texture {
	tex, err := texture.init(1, 1, []u32{pixel}, .Tiled_4x4, space)
	testing.expect_value(t, err, texture.Error.None)
	return tex
}

// Renders one frame through scene_pbr; the caller destroys the framebuffer.
render_pbr :: proc(
	t: ^testing.T,
	mesh: ^meshes.Mesh,
	textures: tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	cam := PBR_ANCHOR_CAMERA,
	shadows_enabled := false,
	shading := shade.Shading.Pbr,
) -> framebuffer.Framebuffer {
	textures := textures
	fb, fb_err := framebuffer.init(64, 64)
	testing.expect_value(t, fb_err, framebuffer.Error.None)
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	ok := scene_pbr(
		&fb,
		mesh,
		&textures,
		material,
		cam,
		&shadow,
		&prepared,
		shadows_enabled,
		shading,
	)
	testing.expect(t, ok, "render ok")
	return fb
}

// Renders the same scene through a 4-worker tiled renderer and expects color and
// depth bit-identical to `serial`.
expect_tiled_matches_serial :: proc(
	t: ^testing.T,
	serial: framebuffer.Framebuffer,
	mesh: ^meshes.Mesh,
	textures: tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	cam := PBR_ANCHOR_CAMERA,
	shadows_enabled := false,
	shading := shade.Shading.Pbr,
	loc := #caller_location,
) {
	textures := textures
	renderer: tiled.Renderer
	testing.expect(t, tiled.renderer_init(&renderer, 4), loc = loc)
	defer tiled.renderer_destroy(&renderer)
	fb, fb_err := framebuffer.init(serial.width, serial.height)
	testing.expect_value(t, fb_err, framebuffer.Error.None, loc = loc)
	defer framebuffer.destroy(&fb)
	ok := tiled.draw_mesh(
		&fb,
		{mesh, textures, material, nil},
		cam,
		&renderer.state,
		{shading, shadows_enabled, true, 0, 0, nil},
	)
	testing.expect(t, ok, "tiled render ok", loc = loc)
	testing.expect(t, slice.equal(fb.color, serial.color), "tiled color parity", loc = loc)
	testing.expect(t, slice.equal(fb.depth, serial.depth), "tiled depth parity", loc = loc)
}

center_pixel :: proc(fb: framebuffer.Framebuffer) -> u32 {
	return fb.color[fb.height / 2 * fb.width + fb.width / 2]
}

red :: proc(pixel: u32) -> u32 {return pixel >> 16 & 0xFF}
green :: proc(pixel: u32) -> u32 {return pixel >> 8 & 0xFF}
blue :: proc(pixel: u32) -> u32 {return pixel & 0xFF}

same_color :: proc(a, b: framebuffer.Framebuffer) -> bool {
	return slice.equal(a.color, b.color)
}

// Pixels of the receiver that shadows change, expecting each to get darker.
expect_shadow_darkens :: proc(
	t: ^testing.T,
	shadowed, lit: framebuffer.Framebuffer,
	loc := #caller_location,
) -> (
	changed: int,
) {
	for color, i in shadowed.color {
		if shadowed.depth[i] > 0 && color != lit.color[i] {
			changed += 1
			testing.expectf(
				t,
				red(color) < red(lit.color[i]),
				"pixel %d: %08x shadowed, %08x lit",
				i,
				color,
				lit.color[i],
				loc = loc,
			)
		}
	}
	return
}
