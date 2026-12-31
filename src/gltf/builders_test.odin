package gltf

// Shared fixtures. A document is assembled from typed arrays; everything built
// here lives in the temp allocator, which the runner frees after each test.

import "core:encoding/base64"
import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:asset"
import meshes "src:mesh"
import "src:vmath"

cat :: proc(parts: ..string) -> string {
	return strings.concatenate(parts, context.temp_allocator)
}

replaced :: proc(source, old, new: string) -> string {
	result, _ := strings.replace(source, old, new, 1, context.temp_allocator)
	return result
}

// The binary chunk and the bufferViews and accessors that describe it.
Fixture :: struct {
	bin:       [dynamic]byte,
	views:     [dynamic]string,
	accessors: [dynamic]string,
}

fixture :: proc() -> Fixture {
	return {
		make([dynamic]byte, context.temp_allocator),
		make([dynamic]string, context.temp_allocator),
		make([dynamic]string, context.temp_allocator),
	}
}

// Appends the data as the next bufferView, aligned to 4, and returns its index.
add_view :: proc(f: ^Fixture, data: []$T, extra := "") -> int {
	for len(f.bin) % 4 != 0 {
		append(&f.bin, 0)
	}
	bytes := slice.to_bytes(data)
	append(
		&f.views,
		fmt.tprintf(
			`{{"buffer":0,"byteOffset":%d,"byteLength":%d%s}}`,
			len(f.bin),
			len(bytes),
			extra,
		),
	)
	append(&f.bin, ..bytes)
	return len(f.views) - 1
}

// Appends the data as a view and a tightly packed accessor over all of it.
add_accessor :: proc(f: ^Fixture, data: []$T, type: string, extra := "") -> int {
	when T == f32 {
		component_type :: 5126
	} else when T == u8 {
		component_type :: 5121
	} else when T == u16 {
		component_type :: 5123
	} else when T == u32 {
		component_type :: 5125
	} else {
		#panic("unsupported component type")
	}
	components: int
	switch type {
	case "SCALAR":
		components = 1
	case "VEC2":
		components = 2
	case "VEC3":
		components = 3
	case "VEC4":
		components = 4
	case "MAT4":
		components = 16
	}
	view := add_view(f, data)
	append(
		&f.accessors,
		fmt.tprintf(
			`{{"bufferView":%d,"componentType":%d,"count":%d,"type":"%s"%s}}`,
			view,
			component_type,
			len(data) / components,
			type,
			extra,
		),
	)
	return len(f.accessors) - 1
}

// The document's JSON; `body` holds the top-level members besides asset,
// buffers, bufferViews and accessors.
document_json :: proc(f: ^Fixture, body: string) -> string {
	return cat(
		`{"asset":{"version":"2.0"},`,
		body,
		fmt.tprintf(`,"buffers":[{{"byteLength":%d}}],"bufferViews":[`, len(f.bin)),
		strings.join(f.views[:], ",", context.temp_allocator),
		`],"accessors":[`,
		strings.join(f.accessors[:], ",", context.temp_allocator),
		`]}`,
	)
}

// One scene over the given nodes and meshes (JSON array contents).
scene_json :: proc(f: ^Fixture, nodes, meshes: string, extra := "", roots := "0") -> string {
	return document_json(
		f,
		cat(
			`"scene":0,"scenes":[{"nodes":[`,
			roots,
			`]}],"nodes":[`,
			nodes,
			`],"meshes":[`,
			meshes,
			`]`,
			extra,
		),
	)
}

scene_glb :: proc(f: ^Fixture, nodes, meshes: string, extra := "", roots := "0") -> []u8 {
	return build_glb(scene_json(f, nodes, meshes, extra, roots), f.bin[:])
}

// Set by scripts/fuzz-seeds.py, to keep the files the tests build as fuzzing seeds.
@(private = "file")
SEED_DIR :: #config(RASTER_SEED_DIR, "")

@(private = "file")
dump_seed :: proc(glb: []u8) {
	if len(glb) > 16384 {
		return
	}
	hash: u64 = 0xcbf29ce484222325
	for b in glb {
		hash = (hash ~ u64(b)) * 0x100000001b3
	}
	_ = os.write_entire_file(fmt.tprintf("%s/%016x.glb", SEED_DIR, hash), glb)
}

build_glb :: proc(json_text: string, bin: []byte) -> []u8 {
	json_padded := (len(json_text) + 3) / 4 * 4
	bin_padded := (len(bin) + 3) / 4 * 4
	out := make([]u8, 12 + 8 + json_padded + 8 + bin_padded, context.temp_allocator)
	copy(out, "glTF")
	endian.unchecked_put_u32le(out[4:], 2)
	endian.unchecked_put_u32le(out[8:], u32(len(out)))
	endian.unchecked_put_u32le(out[12:], u32(json_padded))
	endian.unchecked_put_u32le(out[16:], 0x4E4F534A)
	slice.fill(out[20:20 + json_padded], ' ')
	copy(out[20:], json_text)
	bin_header := 20 + json_padded
	endian.unchecked_put_u32le(out[bin_header:], u32(bin_padded))
	endian.unchecked_put_u32le(out[bin_header + 4:], 0x004E4942)
	copy(out[bin_header + 8:], bin)
	when SEED_DIR != "" {
		dump_seed(out)
	}
	return out
}

// A 1x1 opaque image.
png_bytes :: proc() -> []byte {
	PNG ::
		"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNg" +
		"YGBgAAAABQABeqhXUAAAAABJRU5ErkJggg=="
	decoded, _ := base64.decode(PNG, allocator = context.temp_allocator)
	return decoded
}

// Accessors 0 positions (0,0,0) (1,0,0) (0,1,0), 1 normals +Z, 2 uvs, 3
// indices.
triangle_geometry :: proc() -> Fixture {
	f := fixture()
	add_accessor(&f, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0}, "VEC3")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1}, "VEC2")
	add_accessor(&f, []u16{0, 1, 2}, "SCALAR")
	return f
}

ATTRIBUTES :: `"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3`
PRIMITIVE :: `{` + ATTRIBUTES + `}`
MESH :: `{"primitives":[` + PRIMITIVE + `]}`

// Extra JSON spliced into the textured triangle; each starts with a comma
// except `textures`, which replaces the texture list.
Triangle :: struct {
	root:         string,
	node:         string,
	primitive:    string,
	material:     string,
	texture_info: string,
	base_color:   string, // replaces material 0's baseColorFactor
	materials:    string, // further materials after the first
	textures:     string,
	images:       string, // further images after the first
	image:        []byte, // PNG when nil
}

// Material 0: base color (1, ½, ¼), metallic ¼, roughness ½, textured.
triangle_glb :: proc(spec: Triangle = {}) -> []u8 {
	f := triangle_geometry()
	image := spec.image
	if image == nil {
		image = png_bytes()
	}
	image_view := add_view(&f, image)
	textures := spec.textures if spec.textures != "" else `[{"source":0}]`
	base_color := spec.base_color if spec.base_color != "" else `[1,0.5,0.25,1]`
	extra := cat(
		`,"materials":[{"pbrMetallicRoughness":{"baseColorFactor":`,
		base_color,
		`,`,
		`"metallicFactor":0.25,"roughnessFactor":0.5,"baseColorTexture":{"index":0`,
		spec.texture_info,
		`}}`,
		spec.material,
		`}`,
		spec.materials,
		`],"textures":`,
		textures,
		fmt.tprintf(`,"images":[{{"bufferView":%d,"mimeType":"image/png"}}`, image_view),
		spec.images,
		`]`,
		spec.root,
	)
	return scene_glb(
		&f,
		cat(`{"mesh":0`, spec.node, `}`),
		cat(`{"primitives":[{`, ATTRIBUTES, `,"material":0`, spec.primitive, `}]}`),
		extra,
	)
}

// Three vertices on two joints at (10,0,0) and (0,20,0), weighted (1,0),
// (½,½) and (0,1), all under a mesh node 5 up in z. Accessors: 0 positions,
// 1 normals, 2 joints, 3 weights, 4 indices, 5 inverse bind matrices, 6 key
// times {0, 2}, 7 joint 0 translation keys (10,0,0) and (20,0,0).
skin_geometry :: proc() -> Fixture {
	f := fixture()
	add_accessor(&f, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0}, "VEC3")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
	add_accessor(&f, []u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}, "VEC4")
	add_accessor(&f, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0}, "VEC4")
	add_accessor(&f, []u16{0, 1, 2}, "SCALAR")
	add_accessor(
		&f,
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
	add_accessor(&f, []f32{0, 2}, "SCALAR")
	add_accessor(&f, []f32{10, 0, 0, 20, 0, 0}, "VEC3")
	return f
}

SKIN_ATTRIBUTES :: `"POSITION":0,"NORMAL":1,"JOINTS_0":2,"WEIGHTS_0":3`
SLIDE_ANIMATION ::
	`{"samplers":[{"input":6,"output":7}],` +
	`"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]}`

skinned_glb :: proc(
	f: ^Fixture,
	animations := "",
	attributes := SKIN_ATTRIBUTES,
	node_extra := "",
	primitive_extra := "",
) -> []u8 {
	extra := `,"skins":[{"joints":[1,2],"inverseBindMatrices":5}]`
	if animations != "" {
		extra = cat(extra, `,"animations":[`, animations, `]`)
	}
	return scene_glb(
		f,
		cat(
			`{"mesh":0,"skin":0,"children":[1,2],"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,5,1]`,
			node_extra,
			`},{"translation":[10,0,0]},{"translation":[0,20,0]}`,
		),
		cat(`{"primitives":[{"attributes":{`, attributes, `},"indices":4`, primitive_extra, `}]}`),
		extra,
	)
}

// Parses a GLB that must load into `count` submeshes. On true the caller owns
// the result.
load_ok :: proc(
	t: ^testing.T,
	glb: []u8,
	count := 1,
	loc := #caller_location,
) -> (
	submeshes: [dynamic]Submesh,
	ok: bool,
) {
	err: asset.Error
	submeshes, err = parse(glb, ".")
	ok = err == .None && len(submeshes) == count
	testing.expectf(
		t,
		ok,
		"load: %v with %d submeshes, want %d",
		err,
		len(submeshes),
		count,
		loc = loc,
	)
	if !ok && err == .None {
		destroy(&submeshes)
	}
	return
}

expect_rejected :: proc(
	t: ^testing.T,
	glb: []u8,
	want: asset.Error,
	label: string,
	loc := #caller_location,
) {
	submeshes, err := parse(glb, ".")
	testing.expectf(t, err == want, "%s: got %v, want %v", label, err, want, loc = loc)
	if err == .None {
		destroy(&submeshes)
	}
}

// The direction the first triangle faces.
front :: proc(mesh: ^meshes.Mesh) -> vmath.Vec3 {
	a, b, c := mesh.indices[0], mesh.indices[1], mesh.indices[2]
	origin := mesh.positions[a]
	return vmath.normalize(vmath.cross(mesh.positions[b] - origin, mesh.positions[c] - origin))
}

expect_near :: proc(t: ^testing.T, got, want: vmath.Vec3, loc := #caller_location) {
	close := abs(got.x - want.x) < 1e-5 && abs(got.y - want.y) < 1e-5 && abs(got.z - want.z) < 1e-5
	testing.expectf(t, close, "got %v, want %v", got, want, loc = loc)
}

expect_positions :: proc(
	t: ^testing.T,
	got: []vmath.Vec3,
	want: []vmath.Vec3,
	label: any,
	loc := #caller_location,
) {
	testing.expectf(t, slice.equal(got, want), "%v: got %v, want %v", label, got, want, loc = loc)
}
