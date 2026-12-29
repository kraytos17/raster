package gltf

// The fixtures come from the reference encoders: draco_encoder 1.5.9 (14 bits
// for positions, 12 for texture coordinates) on a unit quad whose texture
// coordinates equal its positions, and basisu 2.1.0 on an 8x8 image of four
// colored quadrants.

import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:testing"
import "src:asset"
import "src:images"

@(private = "file")
DRACO_QUAD ::
	"445241434f02020101000000040201020000011fff0111ff011102ff00000000000100090300000201030902" +
	"00010201010100030301300110030024824a0400000000ff3f00000000000000000000000000000000803f0e" +
	"05010100030301300110030024822600020000008002807000000000ff0f000000000000000000000000803f" +
	"0c"

@(private = "file")
KTX2_ETC1S ::
	"ab4b5458203230bb0d0a1a0a0000000001000000080000000800000000000000000000000100000001000000" +
	"01000000680000002c0000009400000024000000b8000000000000008f000000000000004701000000000000" +
	"020000000000000000000000000000002c0000000000000002002800a3010200030300000800000000000000" +
	"00003f000000000000000000ffffffff1f0000004b545877726974657200426173697320556e697665727361" +
	"6c20322e313000000400020031000000090000002d0000000000000000000000000000000200000000000000" +
	"000000001f40dc0001000040104574839311c0440000000000009240043005400000000004d1ee28004c0000" +
	"00000000206091e377acaaaaaa525555550500c144000000000000f25f4d0098000000000000401801260408" +
	"0000008020724a01c0040000000000000208005807"

@(private = "file")
KTX2_UASTC ::
	"ab4b5458203230bb0d0a1a0a0000000001000000080000000800000000000000000000000100000001000000" +
	"02000000680000002c000000940000002400000000000000000000000000000000000000b800000000000000" +
	"330000000000000040000000000000002c0000000000000002002800a6010200030300001000000000000000" +
	"00007f000000000000000000ffffffff1f0000004b545877726974657200426173697320556e697665727361" +
	"6c20322e3130000028b52ffd2040550100f0f71f00e01f7a00170059e1ff03fed78347ff7f22e803576b8beb" +
	"3f608c010400807040f8cc620a6004"

@(private = "file")
unhex :: proc(text: string) -> []byte {
	bytes, err := hex.decode(transmute([]byte)text, context.temp_allocator)
	assert(err == nil)
	return bytes
}

@(private = "file")
data_uri :: proc(bytes: []byte) -> string {
	encoded := base64.encode(bytes, allocator = context.temp_allocator)
	return fmt.tprintf("data:application/octet-stream;base64,%s", encoded)
}

// A textured quad whose accessors have no bytes outside the Draco data.
@(private = "file")
quad :: proc(draco: []byte, index_count := 6) -> []byte {
	text := fmt.tprintf(
		`{{"asset":{{"version":"2.0"}},` +
		`"extensionsUsed":["KHR_draco_mesh_compression","KHR_texture_basisu"],` +
		`"extensionsRequired":["KHR_draco_mesh_compression","KHR_texture_basisu"],` +
		`"buffers":[{{"uri":"%s","byteLength":%d}}],` +
		`"bufferViews":[{{"buffer":0,"byteLength":%d}}],` +
		`"accessors":[` +
		`{{"componentType":5126,"count":4,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}},` +
		`{{"componentType":5126,"count":4,"type":"VEC2"}},` +
		`{{"componentType":5123,"count":%d,"type":"SCALAR"}}],` +
		`"images":[{{"uri":"%s","mimeType":"image/ktx2"}}],` +
		`"textures":[{{"extensions":{{"KHR_texture_basisu":{{"source":0}}}}}}],` +
		`"materials":[{{"pbrMetallicRoughness":{{"baseColorTexture":{{"index":0}}}}}}],` +
		`"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0,"TEXCOORD_0":1}},` +
		`"indices":2,"material":0,"extensions":{{"KHR_draco_mesh_compression":` +
		`{{"bufferView":0,"attributes":{{"POSITION":0,"TEXCOORD_0":1}}}}}}}}]}}],` +
		`"nodes":[{{"mesh":0}}],"scenes":[{{"nodes":[0]}}],"scene":0}}`,
		data_uri(draco),
		len(draco),
		len(draco),
		index_count,
		data_uri(unhex(KTX2_ETC1S)),
	)
	return transmute([]byte)text
}

@(test)
test_draco_quad_with_basis_texture :: proc(t: ^testing.T) {
	submeshes, err := parse(quad(unhex(DRACO_QUAD)), ".")
	defer destroy(&submeshes)
	testing.expect_value(t, err, asset.Error.None)
	if len(submeshes) != 1 {
		testing.fail_now(t, "no submesh")
	}

	m := &submeshes[0].mesh
	testing.expect_value(t, len(m.positions), 4)
	testing.expect_value(t, len(m.indices), 6)
	testing.expect(t, .Base_Color in submeshes[0].material.present)

	// The two triangles cover the unit square, and every corner keeps its own
	// texture coordinate.
	area: f32
	for at := 0; at + 2 < len(m.indices); at += 3 {
		a := m.positions[m.indices[at]]
		b := m.positions[m.indices[at + 1]]
		c := m.positions[m.indices[at + 2]]
		area += ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
	}
	testing.expectf(t, abs(area - 1) < 0.001, "area %v", area)
	for position, i in m.positions {
		uv := m.uvs[i]
		testing.expectf(
			t,
			abs(uv.x - position.x) < 0.001 && abs(uv.y - position.y) < 0.001,
			"uv %v at %v",
			uv,
			position,
		)
	}
}

@(test)
test_rejects_bad_draco_data :: proc(t: ^testing.T) {
	truncated, truncated_err := parse(quad(unhex(DRACO_QUAD)[:40]), ".")
	defer destroy(&truncated)
	testing.expect_value(t, truncated_err, asset.Error.MalformedGltf)

	miscounted, miscounted_err := parse(quad(unhex(DRACO_QUAD), 9), ".")
	defer destroy(&miscounted)
	testing.expect_value(t, miscounted_err, asset.Error.MalformedGltf)
}

@(test)
test_decode_ktx2 :: proc(t: ^testing.T) {
	quadrants := [4][3]int{{255, 0, 0}, {0, 200, 10}, {30, 60, 250}, {90, 91, 92}}
	for fixture in ([]string{KTX2_ETC1S, KTX2_UASTC}) {
		pixels, width, height, err := images.decode(unhex(fixture))
		defer delete(pixels)
		testing.expect_value(t, err, asset.Error.None)
		testing.expect_value(t, width, 8)
		testing.expect_value(t, height, 8)
		if len(pixels) != 64 {
			continue
		}

		for want, i in quadrants {
			got := pixels[(i / 2) * 4 * 8 + (i % 2) * 4 + 9]
			off := max(
				abs(int(got >> 16 & 0xFF) - want.r),
				abs(int(got >> 8 & 0xFF) - want.g),
				abs(int(got & 0xFF) - want.b),
			)
			testing.expectf(t, got >> 24 == 0xFF && off <= 12, "quadrant %d: %08x", i, got)
		}
	}
}

@(test)
test_rejects_truncated_ktx2 :: proc(t: ^testing.T) {
	pixels, _, _, err := images.decode(unhex(KTX2_UASTC)[:60])
	testing.expect_value(t, err, asset.Error.MalformedImage)
	testing.expect(t, pixels == nil)
}
