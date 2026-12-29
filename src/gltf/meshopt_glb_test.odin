package gltf

import "core:fmt"
import "core:testing"
import "src:vmath"

fx_positions := [?]u8 {
	160,
	0,
	0,
	1,
	60,
	0,
	0,
	0,
	255,
	255,
	1,
	60,
	0,
	0,
	0,
	126,
	125,
	0,
	0,
	1,
	12,
	0,
	0,
	0,
	255,
	1,
	12,
	0,
	0,
	0,
	126,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
}

@(private)
fx_indices := [?]u8{209, 0, 4, 4, 0, 0, 0, 0}
// A one-triangle GLB whose positions and indices are meshopt streams in the
// binary chunk, with a uri-less fallback buffer behind the bufferViews.
@(private = "file")
compressed_triangle :: proc(count: int, declared: bool) -> []byte {
	bin := make([]byte, len(fx_positions) + len(fx_indices))
	defer delete(bin)
	copy(bin, fx_positions[:])
	copy(bin[len(fx_positions):], fx_indices[:])
	extension := "EXT_meshopt_compression" if declared else "KHR_materials_unlit"

	text := fmt.tprintf(
		`{{"asset":{{"version":"2.0"}},"extensionsRequired":["%s"],"scene":0,` +
		`"scenes":[{{"nodes":[0]}}],"nodes":[{{"mesh":0}}],` +
		`"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":1}}]}}],` +
		`"buffers":[{{"byteLength":%d}},{{"byteLength":44}}],"bufferViews":[` +
		`{{"buffer":1,"byteLength":36,"byteStride":12,"extensions":{{` +
		`"EXT_meshopt_compression":{{"buffer":0,"byteLength":%d,"byteStride":12,` +
		`"count":%d,"mode":"ATTRIBUTES"}}}}}},` +
		`{{"buffer":1,"byteOffset":36,"byteLength":6,"extensions":{{` +
		`"EXT_meshopt_compression":{{"buffer":0,"byteOffset":%d,"byteLength":%d,` +
		`"byteStride":2,"count":3,"mode":"INDICES"}}}}}}],"accessors":[` +
		`{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3",` +
		`"min":[0,0,0],"max":[1,1,0]}},` +
		`{{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}}]}}`,
		extension,
		len(bin),
		len(fx_positions),
		count,
		len(fx_positions),
		len(fx_indices),
	)
	return build_glb(text, bin)
}

@(test)
test_meshopt_glb_loads :: proc(t: ^testing.T) {
	submeshes, ok := load_ok(t, compressed_triangle(3, true))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	mesh := submeshes[0].mesh
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 1, 0})

	expect_rejected(t, compressed_triangle(4, true), .MalformedGltf, "wrong element count")
	expect_rejected(t, compressed_triangle(3, false), .MalformedGltf, "undeclared extension")
}
