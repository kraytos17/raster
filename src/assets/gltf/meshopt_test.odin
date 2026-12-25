package gltf

// Fixtures below come from the reference encoder (meshoptimizer 1.3.0,
// version 0 streams); expected outputs from its reference decoder.

import "core:fmt"
import "core:testing"
import "src:assets"
import "src:vmath"

@(private = "file")
expect_decode :: proc(
	t: ^testing.T,
	encoded, expected: []byte,
	stride: int,
	mode: Meshopt_Mode,
	loc := #caller_location,
) {
	out := make([]byte, len(expected))
	defer delete(out)
	ok := meshopt_decode(out, encoded, len(expected) / stride, stride, mode, .None)
	testing.expect(t, ok, "decode failed", loc = loc)
	differing := 0
	for value, i in out {
		differing += 1 if value != expected[i] else 0
	}
	testing.expect_value(t, differing, 0, loc = loc)
}

// Constant, slowly changing, stepping and noisy byte columns, so every group
// mode occurs across two attribute blocks. Mirrors the fixture generator.
@(private = "file")
attribute_pattern :: proc(element, column: int) -> byte {
	switch {
	case column < 4:
		return byte(7 + column)
	case column < 8:
		return byte((element >> 1) + column)
	case column < 12:
		return byte(element * 5 + column)
	}
	return byte((u32(element * 16 + column) * 2654435761) >> 24)
}

@(test)
test_meshopt_attributes :: proc(t: ^testing.T) {
	expect_decode(t, fx_small_enc[:], fx_small_dec[:], 4, .Attributes)

	expected := make([]byte, 300 * 16)
	defer delete(expected)
	for &value, i in expected {
		value = attribute_pattern(i / 16, i % 16)
	}
	expect_decode(t, fx_large_enc[:], expected, 16, .Attributes)
}

@(test)
test_meshopt_index_modes :: proc(t: ^testing.T) {
	expect_decode(t, fx_tri2_enc[:], fx_tri2_dec[:], 2, .Triangles)
	expect_decode(t, fx_tri4_enc[:], fx_tri4_dec[:], 4, .Triangles)
	expect_decode(t, fx_idx_enc[:], fx_idx_dec[:], 4, .Indices)
}

// Filtered output may differ from the reference by one unit per integer
// component.
@(private = "file")
expect_filtered :: proc(
	t: ^testing.T,
	encoded, expected: []byte,
	stride, component: int,
	filter: Meshopt_Filter,
	loc := #caller_location,
) {
	out := make([]byte, len(expected))
	defer delete(out)
	ok := meshopt_decode(out, encoded, len(expected) / stride, stride, .Attributes, filter)
	testing.expect(t, ok, "decode failed", loc = loc)
	for at := 0; at < len(out); at += component {
		got, want: int
		if component == 1 {
			got, want = int(i8(out[at])), int(i8(expected[at]))
		} else {
			got = int(i16(u16(out[at]) | u16(out[at + 1]) << 8))
			want = int(i16(u16(expected[at]) | u16(expected[at + 1]) << 8))
		}
		testing.expectf(t, abs(got - want) <= 1, "byte %d: %d != %d", at, got, want, loc = loc)
	}
}

@(test)
test_meshopt_filters :: proc(t: ^testing.T) {
	expect_filtered(t, fx_oct4_enc[:], fx_oct4_dec[:], 4, 1, .Octahedral)
	expect_filtered(t, fx_oct8_enc[:], fx_oct8_dec[:], 8, 2, .Octahedral)
	expect_filtered(t, fx_quat_enc[:], fx_quat_dec[:], 8, 2, .Quaternion)

	out := make([]byte, len(fx_exp_dec))
	defer delete(out)
	testing.expect(t, meshopt_decode(out, fx_exp_enc[:], 4, 8, .Attributes, .Exponential))
	differing := 0
	for value, i in out {
		differing += 1 if value != fx_exp_dec[i] else 0
	}
	testing.expect_value(t, differing, 0)
}

@(test)
test_meshopt_rejects_malformed :: proc(t: ^testing.T) {
	Case :: struct {
		encoded: []byte,
		count:   int,
		stride:  int,
		mode:    Meshopt_Mode,
	}
	cases := []Case {
		{fx_small_enc[:], 3, 4, .Attributes},
		{fx_large_enc[:], 300, 16, .Attributes},
		{fx_tri2_enc[:], len(fx_tri2_dec) / 2, 2, .Triangles},
		{fx_idx_enc[:], len(fx_idx_dec) / 4, 4, .Indices},
	}
	for c in cases {
		out := make([]byte, c.count * c.stride)
		defer delete(out)
		for length in 0 ..< len(c.encoded) {
			ok := meshopt_decode(out, c.encoded[:length], c.count, c.stride, c.mode, .None)
			testing.expectf(t, !ok, "%v accepted %d of %d bytes", c.mode, length, len(c.encoded))
		}

		longer := make([]byte, len(c.encoded) + 1)
		defer delete(longer)
		copy(longer, c.encoded)
		ok := meshopt_decode(out, longer, c.count, c.stride, c.mode, .None)
		testing.expectf(t, !ok, "%v accepted an extra byte", c.mode)

		wrong := make([]byte, len(c.encoded))
		defer delete(wrong)
		copy(wrong, c.encoded)
		wrong[0] ~= 0xff
		ok = meshopt_decode(out, wrong, c.count, c.stride, c.mode, .None)
		testing.expectf(t, !ok, "%v accepted a wrong header", c.mode)
	}

	out: [12]byte
	testing.expect(t, !meshopt_decode(out[:], fx_small_enc[:], 3, 4, .Attributes, .Quaternion))
	testing.expect(t, !meshopt_decode(out[:], fx_small_enc[:], 3, 4, .Indices, .Exponential))
}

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
	glb := compressed_triangle(3, true)
	defer delete(glb)
	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	if err != .None {
		return
	}
	defer destroy_submeshes(&submeshes)
	mesh := submeshes[0].mesh
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 1, 0})

	wrong := compressed_triangle(4, true)
	defer delete(wrong)
	_, wrong_err := parse_bytes(wrong, ".")
	testing.expect_value(t, wrong_err, assets.Asset_Error.MalformedGltf)

	undeclared := compressed_triangle(3, false)
	defer delete(undeclared)
	_, undeclared_err := parse_bytes(undeclared, ".")
	testing.expect_value(t, undeclared_err, assets.Asset_Error.MalformedGltf)
}
