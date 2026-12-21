package render

import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import tx "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"
import "src:vmath"

@(private)
make_test_triangle :: proc(normal: vmath.Vec3, allocator := context.allocator) -> assets.Mesh {
	mesh := assets.Mesh{}
	append(&mesh.positions, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0})
	append(&mesh.normals, normal, normal, normal)
	append(&mesh.uvs, {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5})
	append(&mesh.indices, 0, 1, 2, 0, 2, 1)
	return mesh
}

// Shadow fixture from test_scene.cpp: face-on receiver plus an occluder
// square perpendicular to the sun, behind the main camera.
@(private)
make_test_shadow_scene :: proc(allocator := context.allocator) -> assets.Mesh {
	sun := vmath.Vec3{0, 0.6, 0.8}
	center := vmath.Vec3{0, 3, 4}
	side := vmath.normalize(vmath.cross(sun, vmath.Vec3{0, 1, 0}))
	up := vmath.normalize(vmath.cross(sun, side))
	half := f32(3)
	corners := [4]vmath.Vec3 {
		{
			center.x - half * side.x - half * up.x,
			center.y - half * side.y - half * up.y,
			center.z - half * side.z - half * up.z,
		},
		{
			center.x + half * side.x - half * up.x,
			center.y + half * side.y - half * up.y,
			center.z + half * side.z - half * up.z,
		},
		{
			center.x + half * side.x + half * up.x,
			center.y + half * side.y + half * up.y,
			center.z + half * side.z + half * up.z,
		},
		{
			center.x - half * side.x + half * up.x,
			center.y - half * side.y + half * up.y,
			center.z - half * side.z + half * up.z,
		},
	}
	facing := vmath.Vec3{0, 0.6, 0.8}
	mesh := assets.Mesh{}
	append(
		&mesh.positions,
		{-1, -1, 0},
		{1, -1, 0},
		{0, 1, 0},
		corners[0],
		corners[1],
		corners[2],
		corners[3],
	)
	append(&mesh.normals, facing, facing, facing, facing, facing, facing, facing)
	append(
		&mesh.uvs,
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
		{0.5, 0.5},
	)
	append(&mesh.indices, 0, 1, 2, 0, 2, 1, 3, 4, 5, 3, 5, 6, 3, 5, 4, 3, 6, 5)
	return mesh
}

@(private)
PBR_ANCHOR_CAMERA :: camera.FREE_LOOK_CAMERA {
	position = {0.1, -0.2, 3.5},
	yaw      = 0.07,
	pitch    = 0.03,
}

@(private)
make_pbr_test_texture :: proc(t: ^testing.T, pixel: u32, space: tx.Color_Space) -> tx.Texture2D {
	tex, err := tx.init(1, 1, []u32{pixel}, .Tiled_4x4, space)
	testing.expect_value(t, err, tx.Error.None)
	return tex
}

// Renders one frame through scene_pbr; caller destroys the framebuffer.
@(private)
render_pbr_anchor :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	textures: ^tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	width, height: int,
	cam: camera.FREE_LOOK_CAMERA,
	shadows_enabled: bool,
	shading: floor.Shading,
) -> memory.Framebuffer {
	fb, fb_err := memory.framebuffer_init(width, height)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	ok := scene_pbr(
		&fb,
		mesh,
		textures,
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

// Renders the same scene through a 4-worker tiled renderer and expects
// bit-identical color and depth to the serial frame.
@(private)
expect_tiled_matches_serial :: proc(
	t: ^testing.T,
	mesh: ^assets.Mesh,
	textures: ^tiled.Pbr_Scene_Textures,
	material: pbr.Material,
	width, height: int,
	cam: camera.FREE_LOOK_CAMERA,
	shadows_enabled: bool,
	shading: floor.Shading,
	serial: ^memory.Framebuffer,
) {
	renderer: tiled.Tile_Renderer
	testing.expect(t, tiled.tile_renderer_init(&renderer, 4))
	defer tiled.tile_renderer_destroy(&renderer)

	tiled_fb, tiled_err := memory.framebuffer_init(width, height)
	testing.expect_value(t, tiled_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&tiled_fb)
	testing.expect(
		t,
		tiled.scene_tiled(
			&tiled_fb,
			mesh,
			textures,
			material,
			cam,
			&renderer.state,
			shadows_enabled,
			shading,
		),
		"tiled render ok",
	)
	testing.expect(t, slice.equal(tiled_fb.color, serial.color), "tiled color parity")
	testing.expect(t, slice.equal(tiled_fb.depth, serial.depth), "tiled depth parity")
}
