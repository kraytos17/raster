package gltf

import "core:testing"
import "src:assets"
import "src:vmath"

@(test)
test_gltf_glb_triangle_with_texture :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(triangle_json(len(bin), len(png), "", ""), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material

	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, len(mesh.indices), 3)
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3{0, 0, 1})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2{0, 1})
	testing.expect_value(t, mesh.indices[2], u32(2))
	testing.expect_value(t, material.factors.base_color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, material.factors.metallic, f32(0.25))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(0.5))
	testing.expect(t, material.has_base_color_texture, "base texture loaded")
	testing.expect_value(t, material.base_color_texture.levels[0].width, 1)
	testing.expect_value(t, material.base_color_texture.levels[0].height, 1)
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4{1, 0, 0, 1})
	}
}

@(test)
test_gltf_node_translation_scale :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(
		triangle_json(len(bin), len(png), `,"translation":[10,0,0],"scale":[2,2,2]`, ""),
		bin,
	)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{10, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{12, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{10, 2, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3{0, 0, 1})
}

@(test)
test_gltf_node_quaternion :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(
		triangle_json(len(bin), len(png), `,"rotation":[0,0,0.7071068,0.7071068]`, ""),
		bin,
	)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect(
		t,
		abs(mesh.positions[1].x) < 1e-5 && abs(mesh.positions[1].y - 1) < 1e-5,
		"+X rotates to +Y under 90 degree Z quaternion",
	)
}


@(test)
test_gltf_missing_normals_computed :: proc(t: ^testing.T) {
	bin := make([]byte, 36)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	defer delete(bin)
	json_text :=
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` +
		`"nodes":[{"mesh":0}],` +
		`"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` +
		`"buffers":[{"byteLength":36}],` +
		`"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36}],` +
		`"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}]}`
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3{0, 0, 1})
	}
}
