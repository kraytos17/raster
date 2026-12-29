package gltf

import "core:fmt"
import "core:slice"
import "core:testing"
import "src:asset"
import "src:pbr"
import "src:vmath"

@(test)
test_interleaved_accessors_follow_stride_and_offset :: proc(t: ^testing.T) {
	f := fixture()
	// Position and normal pairs, 24 bytes apart.
	view := add_view(
		&f,
		[]f32{0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 1, 0, 0, 1, 0, 1, 0, 0},
		`,"byteStride":24`,
	)
	for offset in ([]int{0, 12}) {
		append(
			&f.accessors,
			fmt.tprintf(
				`{{"bufferView":%d,"byteOffset":%d,"componentType":5126,"count":3,"type":"VEC3"}}`,
				view,
				offset,
			),
		)
	}
	glb := scene_glb(&f, `{"mesh":0}`, `{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1}}]}`)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	mesh := &submeshes[0].mesh
	expect_positions(t, mesh.positions[:], {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}, "positions")
	expect_positions(t, mesh.normals[:], {{0, 0, 1}, {0, 1, 0}, {1, 0, 0}}, "normals")
	// Without indices the vertices are drawn in order.
	testing.expect(t, slice.equal(mesh.indices[:], []u32{0, 1, 2}))
}

// Three VEC3 positions stored as `data` with the given component type.
@(private = "file")
typed_positions :: proc(data: []$T, component_type: int, normalized: string) -> []u8 {
	f := fixture()
	view := add_view(&f, data)
	append(
		&f.accessors,
		fmt.tprintf(
			`{{"bufferView":%d,"componentType":%d,"count":3,"type":"VEC3"%s}}`,
			view,
			component_type,
			normalized,
		),
	)
	return scene_glb(
		&f,
		`{"mesh":0}`,
		`{"primitives":[{"attributes":{"POSITION":0}}]}`,
		`,"extensionsRequired":["KHR_mesh_quantization"]`,
	)
}

@(test)
test_integer_components_decode :: proc(t: ^testing.T) {
	NORMALIZED :: `,"normalized":true`
	Case :: struct {
		label: string,
		glb:   []u8,
		want:  [3]vmath.Vec3,
	}
	// Signed types clamp their most negative value to -1.
	cases := []Case {
		{
			"u8 normalized",
			typed_positions([]u8{0, 0, 0, 255, 0, 0, 0, 51, 0}, 5121, NORMALIZED),
			{{0, 0, 0}, {1, 0, 0}, {0, 0.2, 0}},
		},
		{
			"i8 normalized",
			typed_positions([]i8{-128, 0, 0, 127, 0, 0, 0, -127, 0}, 5120, NORMALIZED),
			{{-1, 0, 0}, {1, 0, 0}, {0, -1, 0}},
		},
		{
			"u16 normalized",
			typed_positions([]u16{0, 0, 0, 65535, 0, 0, 0, 13107, 0}, 5123, NORMALIZED),
			{{0, 0, 0}, {1, 0, 0}, {0, 0.2, 0}},
		},
		{
			"i16 normalized",
			typed_positions([]i16{-32768, 0, 0, 32767, 0, 0, 0, -32767, 0}, 5122, NORMALIZED),
			{{-1, 0, 0}, {1, 0, 0}, {0, -1, 0}},
		},
		{
			"i32 normalized",
			typed_positions(
				[]i32{min(i32), 0, 0, max(i32), 0, 0, 0, max(i32), 0},
				5124,
				NORMALIZED,
			),
			{{-1, 0, 0}, {1, 0, 0}, {0, 1, 0}},
		},
		{
			"i16 quantized",
			typed_positions([]i16{-100, 0, 0, 100, 0, 0, 0, 100, 0}, 5122, ""),
			{{-100, 0, 0}, {100, 0, 0}, {0, 100, 0}},
		},
	}
	for &c in cases {
		submeshes, ok := load_ok(t, c.glb)
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		expect_positions(t, submeshes[0].mesh.positions[:], c.want[:], c.label)
	}

	unnormalized := typed_positions([]i32{0, 0, 0, 1, 0, 0, 0, 1, 0}, 5124, "")
	expect_rejected(t, unnormalized, .UnsupportedGltf, "i32 unnormalized")
	not_bool := typed_positions([]u8{0, 0, 0, 1, 0, 0, 0, 1, 0}, 5121, `,"normalized":1`)
	expect_rejected(t, not_bool, .MalformedGltf, "normalized is not a boolean")
}

// Positions replaced at vertex 1 through a sparse accessor, with or without a
// base view under it.
@(private = "file")
sparse_positions :: proc(indices: []$T, has_base: bool, count := 1) -> []u8 {
	f := triangle_geometry()
	index_view := add_view(&f, indices)
	value_view := add_view(&f, []f32{5, 5, 5})
	base := `"bufferView":0,` if has_base else ""
	component_type := 5121 if T == u8 else 5123 if T == u16 else 5125
	append(
		&f.accessors,
		fmt.tprintf(
			`{{%s"componentType":5126,"count":3,"type":"VEC3","sparse":{{"count":%d,` +
			`"indices":{{"bufferView":%d,"componentType":%d}},"values":{{"bufferView":%d}}}}}}`,
			base,
			count,
			index_view,
			component_type,
			value_view,
		),
	)
	return scene_glb(
		&f,
		`{"mesh":0}`,
		`{"primitives":[{"attributes":{"POSITION":4},"indices":3}]}`,
	)
}

// A sparse JOINTS_0 override widens each component to a u32; copying the packed
// bytes would pack four joints into one word.
@(test)
test_sparse_joints_widen_each_component :: proc(t: ^testing.T) {
	for component_type in ([]int{5121, 5123}) {
		f2 := fixture()
		add_accessor(&f2, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0}, "VEC3")
		add_accessor(&f2, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
		base_view := add_view(&f2, []u16{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0})
		index_view := add_view(&f2, []u16{1})
		value_view: int
		if component_type == 5121 {
			value_view = add_view(&f2, []u8{1, 0, 1, 0})
		} else {
			value_view = add_view(&f2, []u16{1, 0, 1, 0})
		}
		append(
			&f2.accessors,
			fmt.tprintf(
				`{{"bufferView":%d,"componentType":%d,"count":3,"type":"VEC4",` +
				`"sparse":{{"count":1,"indices":{{"bufferView":%d,"componentType":5123}},` +
				`"values":{{"bufferView":%d}}}}}}`,
				base_view,
				component_type,
				index_view,
				value_view,
			),
		)
		add_accessor(&f2, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0}, "VEC4")
		add_accessor(&f2, []u16{0, 1, 2}, "SCALAR")
		add_accessor(
			&f2,
			[]f32 {
				1,
				0,
				0,
				0,
				0,
				1,
				0,
				0,
				0,
				0,
				1,
				0,
				0,
				0,
				0,
				1,
				1,
				0,
				0,
				0,
				0,
				1,
				0,
				0,
				0,
				0,
				1,
				0,
				0,
				0,
				0,
				1,
			},
			"MAT4",
		)
		submeshes, ok := load_ok(t, skinned_glb(&f2))
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		want: []u32 = {1, 0, 1, 0}
		testing.expectf(
			t,
			slice.equal(submeshes[0].bind_joints[4:8], want),
			"componentType %d: joints %v",
			component_type,
			submeshes[0].bind_joints[4:8],
		)
	}
}

@(test)
test_sparse_accessor_overrides_listed_elements :: proc(t: ^testing.T) {
	Case :: struct {
		label: string,
		glb:   []u8,
		want:  [3]vmath.Vec3,
	}
	cases := []Case {
		{"u8 over a view", sparse_positions([]u8{1}, true), {{0, 0, 0}, {5, 5, 5}, {0, 1, 0}}},
		{"u16 over a view", sparse_positions([]u16{1}, true), {{0, 0, 0}, {5, 5, 5}, {0, 1, 0}}},
		{"u32 over a view", sparse_positions([]u32{1}, true), {{0, 0, 0}, {5, 5, 5}, {0, 1, 0}}},
		{"over zeros", sparse_positions([]u16{1}, false), {{0, 0, 0}, {5, 5, 5}, {0, 0, 0}}},
	}
	for &c in cases {
		submeshes, ok := load_ok(t, c.glb)
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		expect_positions(t, submeshes[0].mesh.positions[:], c.want[:], c.label)
	}

	expect_rejected(t, sparse_positions([]u16{3}, true), .MalformedGltf, "index past count")
	expect_rejected(t, sparse_positions([]u16{1}, true, 2), .MalformedGltf, "values past the end")

	// With no view behind it, a count is bounded only by the loader.
	f := triangle_geometry()
	append(
		&f.accessors,
		`{"componentType":5126,"count":4000000000,"type":"VEC3","sparse":{"count":1,` +
		`"indices":{"bufferView":0,"componentType":5123},"values":{"bufferView":0}}}`,
	)
	huge := scene_glb(&f, `{"mesh":0}`, `{"primitives":[{"attributes":{"POSITION":4}}]}`)
	expect_rejected(t, huge, .UnsupportedGltf, "billions of unbacked elements")
	expect_rejected(t, sparse_positions([]u16{1}, true, -1), .MalformedGltf, "negative count")
}

@(test)
test_sparse_accessor_overrides_indices :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, values: []$T, component_type: int) {
		f := triangle_geometry()
		base := add_view(&f, []T{0, 0, 0})
		at := add_view(&f, []u8{1, 2})
		value_view := add_view(&f, values)
		append(
			&f.accessors,
			fmt.tprintf(
				`{{"bufferView":%d,"componentType":%d,"count":3,"type":"SCALAR","sparse":{{` +
				`"count":2,"indices":{{"bufferView":%d,"componentType":5121}},` +
				`"values":{{"bufferView":%d}}}}}}`,
				base,
				component_type,
				at,
				value_view,
			),
		)
		glb := scene_glb(
			&f,
			`{"mesh":0}`,
			`{"primitives":[{"attributes":{"POSITION":0},"indices":4}]}`,
		)
		submeshes, ok := load_ok(t, glb)
		if !ok {
			return
		}
		defer destroy(&submeshes)
		got := submeshes[0].mesh.indices[:]
		testing.expectf(t, slice.equal(got, []u32{0, 2, 1}), "%d: %v", component_type, got)
	}
	check(t, []u8{2, 1}, 5121)
	check(t, []u16{2, 1}, 5123)
	check(t, []u32{2, 1}, 5125)
}

@(private = "file")
indexed_triangle :: proc(indices: []$T, extra := "") -> []u8 {
	f := triangle_geometry()
	accessor := add_accessor(&f, indices, "SCALAR", extra)
	primitive := fmt.tprintf(
		`{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":%d}}]}}`,
		accessor,
	)
	return scene_glb(&f, `{"mesh":0}`, primitive)
}

@(test)
test_index_component_types :: proc(t: ^testing.T) {
	glbs := [][]u8 {
		indexed_triangle([]u8{2, 0, 1}),
		indexed_triangle([]u16{2, 0, 1}),
		indexed_triangle([]u32{2, 0, 1}),
	}
	for glb, i in glbs {
		submeshes, ok := load_ok(t, glb)
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		got := submeshes[0].mesh.indices[:]
		testing.expectf(t, slice.equal(got, []u32{2, 0, 1}), "case %d: %v", i, got)
	}

	expect_rejected(t, indexed_triangle([]u16{0, 1, 3}), .MalformedGltf, "index == vertex count")
	// The high half of a 32-bit index is significant.
	expect_rejected(t, indexed_triangle([]u32{0, 1, 0x10000}), .MalformedGltf, "u32 out of range")
	expect_rejected(t, indexed_triangle([]f32{0, 1, 2}), .UnsupportedGltf, "float indices")
	normalized := indexed_triangle([]u16{0, 1, 2}, `,"normalized":true`)
	expect_rejected(t, normalized, .MalformedGltf, "normalized indices")
}

@(test)
test_accessors_stay_inside_the_buffer :: proc(t: ^testing.T) {
	Case :: struct {
		label:    string,
		accessor: string,
	}
	cases := []Case {
		{"one element too many", `"bufferView":0,"count":4`},
		{"huge count", `"bufferView":0,"count":4000000000`},
		{"zero count", `"bufferView":0,"count":0`},
		{"offset past the end", `"bufferView":0,"byteOffset":4,"count":3`},
		{"negative offset", `"bufferView":0,"byteOffset":-4,"count":3`},
		{"view out of range", `"bufferView":1,"count":3`},
		{"no view and not sparse", `"count":3`},
	}
	for c in cases {
		f := fixture()
		add_view(&f, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
		append(&f.accessors, cat(`{"componentType":5126,"type":"VEC3",`, c.accessor, `}`))
		glb := scene_glb(&f, `{"mesh":0}`, `{"primitives":[{"attributes":{"POSITION":0}}]}`)
		expect_rejected(t, glb, .MalformedGltf, c.label)
	}
}

@(test)
test_texture_coordinate_set_is_selected :: proc(t: ^testing.T) {
	Case :: struct {
		texture_info: string,
		texcoord:     int,
		transform:    pbr.Uv_Transform,
	}
	identity := pbr.material_default().transforms[.Base_Color]
	cases := []Case {
		{"", 0, identity},
		{`,"texCoord":1`, 1, identity},
		// KHR_texture_transform's texCoord wins over the texture info's.
		{
			`,"texCoord":0,"extensions":{"KHR_texture_transform":` +
			`{"offset":[0.25,0.5],"rotation":0.5,"scale":[2,3],"texCoord":1}}`,
			1,
			{offset = {0.25, 0.5}, rotation = 0.5, scale = {2, 3}},
		},
	}
	for c in cases {
		submeshes, ok := load_ok(t, triangle_glb({texture_info = c.texture_info}))
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		factors := submeshes[0].material.factors
		testing.expectf(t, factors.texcoords[.Base_Color] == c.texcoord, "%s", c.texture_info)
		testing.expect_value(t, factors.transforms[.Base_Color], c.transform)
	}
}

@(test)
test_second_uv_set_is_loaded :: proc(t: ^testing.T) {
	f := triangle_geometry()
	second := add_accessor(&f, []f32{0.25, 0.75, 0.5, 0.5, 1, 0}, "VEC2")
	primitive := fmt.tprintf(
		`{{"primitives":[{{"attributes":{{"POSITION":0,"TEXCOORD_0":2,"TEXCOORD_1":%d}}}}]}}`,
		second,
	)
	submeshes, ok := load_ok(t, scene_glb(&f, `{"mesh":0}`, primitive))
	if !ok {
		return
	}
	defer destroy(&submeshes)
	got := submeshes[0].mesh.uv1s[:]
	testing.expect(t, slice.equal(got, []vmath.Vec2{{0.25, 0.75}, {0.5, 0.5}, {1, 0}}))
	testing.expect_value(t, submeshes[0].mesh.uvs[1], vmath.Vec2{1, 0})
}

@(test)
test_rejects_unnormalized_integer_normals :: proc(t: ^testing.T) {
	f := triangle_geometry()
	bytes := add_accessor(&f, []u8{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
	primitive := fmt.tprintf(
		`{{"primitives":[{{"attributes":{{"POSITION":0,"NORMAL":%d}}}}]}}`,
		bytes,
	)
	glb := scene_glb(&f, `{"mesh":0}`, primitive)
	expect_rejected(t, glb, asset.Error.UnsupportedGltf, "unnormalized u8 normals")
}
