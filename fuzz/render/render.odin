package render_fuzz

import common "../common"
import "core:slice"
import "src:framebuffer"
import meshes "src:mesh"
import "src:render"
import "src:render/anchor"
import "src:texture"
import "src:tiled"
import "src:vmath"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

@(private = "file")
random_mesh :: proc(r: ^common.Reader, triangles: int, spread: f32) -> meshes.Mesh {
	mesh := meshes.Mesh {
		topology = .Triangles,
	}

	reserve(&mesh.positions, triangles * 3)
	reserve(&mesh.normals, triangles * 3)
	reserve(&mesh.uvs, triangles * 3)
	reserve(&mesh.tangents, triangles * 3)
	reserve(&mesh.indices, triangles * 3)
	for _ in 0 ..< triangles {
		base := u32(len(mesh.positions))
		for _ in 0 ..< 3 {
			append(
				&mesh.positions,
				{
					common.f32_value(r, -spread, spread),
					common.f32_value(r, -spread, spread),
					common.f32_value(r, -spread, spread),
				},
			)
			append(
				&mesh.normals,
				vmath.normalize(
					{
						common.f32_value(r, -1, 1),
						common.f32_value(r, -1, 1),
						common.f32_value(r, -1, 1),
					},
				),
			)
			append(&mesh.uvs, {common.f32_value(r, 0, 2), common.f32_value(r, 0, 2)})
			append(&mesh.tangents, vmath.Vec4{1, 0, 0, 1})
			append(&mesh.indices, base + u32(len(mesh.indices) - int(base)))
		}
	}
	return mesh
}

target :: proc(data: []byte) {
	r := common.reader(data)
	triangles := common.int_value(&r, 1, 512)
	mesh := random_mesh(&r, triangles, 2)
	defer meshes.destroy(&mesh)

	pixels := make([]u32, 64)
	defer delete(pixels)
	for &pixel in pixels {
		pixel = u32(common.uint_value(&r, 4))
	}

	tex, tex_err := texture.init(8, 8, pixels, .Tiled_4x4, .Srgb)
	common.require(tex_err == .None, "texture init")
	defer texture.destroy(&tex)

	deferred := common.bool_value(&r)
	hiz := common.bool_value(&r)

	serial: tiled.Renderer
	common.require(tiled.renderer_init(&serial, 1), "serial renderer")
	defer tiled.renderer_destroy(&serial)

	serial.state.use_hierarchical_z = hiz
	serial.state.use_deferred_shading = deferred
	threaded: tiled.Renderer
	common.require(tiled.renderer_init(&threaded, 4), "threaded renderer")
	defer tiled.renderer_destroy(&threaded)

	threaded.state.use_hierarchical_z = hiz
	threaded.state.use_deferred_shading = deferred
	a, a_err := framebuffer.init(64, 48)
	common.require(a_err == .None, "framebuffer a")
	defer framebuffer.destroy(&a)

	b, b_err := framebuffer.init(64, 48)
	common.require(b_err == .None, "framebuffer b")
	defer framebuffer.destroy(&b)
	common.require(
		render.obj_frame(&a, &mesh, &tex, &serial, anchor.CAMERA),
		"serial frame renders",
	)
	common.require(
		render.obj_frame(&b, &mesh, &tex, &threaded, anchor.CAMERA),
		"threaded frame renders",
	)

	common.require(slice.equal(a.color, b.color), "serial and threaded colours agree")
	common.require(slice.equal(a.hdr, b.hdr), "serial and threaded hdr agrees")
}
