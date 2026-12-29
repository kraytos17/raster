package mesh

import "core:math"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "src:asset"
import "src:logs"
import "src:manifest"
import "src:vmath"

// What each index triple draws. Lines store a segment as (a, b, b) and points
// as (a, a, a), so code that walks triples works on every topology.
Topology :: enum {
	Triangles,
	Lines,
	Points,
}

Mesh :: struct {
	topology:    Topology,
	arena:       ^vmem.Arena,
	arena_owned: bool,
	positions:   [dynamic]vmath.Vec3,
	normals:     [dynamic]vmath.Vec3,
	uvs:         [dynamic]vmath.Vec2,
	uv1s:        [dynamic]vmath.Vec2,
	tangents:    [dynamic]vmath.Vec4, // xyz tangent, w handedness (+1 / -1)
	colors:      [dynamic]vmath.Vec4,
	indices:     [dynamic]u32,
}

destroy :: proc(mesh: ^Mesh) {
	if mesh.arena_owned {
		vmem.arena_destroy(mesh.arena)
		free(mesh.arena)
		mesh^ = {}
		return
	}

	delete(mesh.positions)
	delete(mesh.normals)
	delete(mesh.uvs)
	delete(mesh.uv1s)
	delete(mesh.tangents)
	delete(mesh.colors)
	delete(mesh.indices)
}

@(private = "file")
Obj_Vertex_Key :: struct {
	position, uv, normal: u32,
}

@(private = "file")
Raw_Face_Index :: struct {
	position, uv, normal: i32,
}

@(private = "file")
is_obj_space :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t'
}

// A finite number.
@(private = "file")
parse_obj_float :: proc(token: string) -> (value: f32, ok: bool) {
	value = strconv.parse_f32(token) or_return
	return value, !math.is_nan(value) && !math.is_inf(value)
}

// Strict int32 token: optional '-', digits only, non-zero, in range.
@(private = "file")
parse_obj_integer :: proc(token: string) -> (value: i32, ok: bool) {
	body := token
	if strings.has_prefix(body, "-") {
		body = body[1:]
	}
	if body == "" {
		return 0, false
	}
	for r in body {
		if r < '0' || r > '9' {
			return 0, false
		}
	}

	parsed, parse_ok := strconv.parse_i64(token, 10)
	if !parse_ok || parsed == 0 || parsed > 0x7FFF_FFFF || parsed < -0x8000_0000 {
		return 0, false
	}
	return i32(parsed), true
}

@(private = "file")
parse_face_index :: proc(token: string) -> (raw: Raw_Face_Index, err: asset.Error) {
	first := strings.index_byte(token, '/')
	if first < 0 {
		return {}, asset.fail(.Mesh, .UnsupportedFaceIndex, "face corner %q has no slash, only position/uv/normal is supported", token)
	}

	rest := token[first + 1:]
	second_rel := strings.index_byte(rest, '/')
	if second_rel < 0 {
		return {}, asset.fail(.Mesh, .UnsupportedFaceIndex, "face corner %q has one slash, only position/uv/normal is supported", token)
	}

	second := first + 1 + second_rel
	// Empty UV or empty normal, or a third slash, is unsupported.
	if second == first + 1 ||
	   second + 1 >= len(token) ||
	   strings.index_byte(token[second + 1:], '/') >= 0 {
		return {}, asset.fail(.Mesh, .UnsupportedFaceIndex, "face corner %q has an empty uv or normal or a third slash, only position/uv/normal is supported", token)
	}

	position, p_ok := parse_obj_integer(token[:first])
	uv, u_ok := parse_obj_integer(token[first + 1:second])
	normal, n_ok := parse_obj_integer(token[second + 1:])
	if !p_ok || !u_ok || !n_ok {
		return {}, asset.fail(.Mesh, .MalformedFace, "face corner %q: valid position: %v, uv: %v, normal: %v, each must be a non-zero 32-bit whole number", token, p_ok, u_ok, n_ok)
	}
	return Raw_Face_Index{position, uv, normal}, .None
}

@(private = "file")
resolve_obj_index :: proc(index: i32, count: int) -> (resolved: u32, err: asset.Error) {
	signed_count := i64(count)
	signed_index := i64(index)
	position := index > 0 ? signed_index - 1 : signed_count + signed_index
	if position < 0 || position >= signed_count || position > i64(max(u32)) {
		return 0, .IndexOutOfBounds
	}
	return u32(position), .None
}

@(private)
Tangent_Pair :: struct {
	direction, bitangent: vmath.Vec3,
}

@(private)
triangle_tangents :: proc(p0, p1, p2: vmath.Vec3, uv0, uv1, uv2: vmath.Vec2) -> Tangent_Pair {
	edge1 := p1 - p0
	edge2 := p2 - p0
	delta1 := vmath.Vec2{uv1.x - uv0.x, uv1.y - uv0.y}
	delta2 := vmath.Vec2{uv2.x - uv0.x, uv2.y - uv0.y}
	denominator := delta1.x * delta2.y - delta2.x * delta1.y
	if denominator == 0 {
		return {}
	}

	scale := 1 / denominator
	return Tangent_Pair {
		direction = {
			(edge1.x * delta2.y - edge2.x * delta1.y) * scale,
			(edge1.y * delta2.y - edge2.y * delta1.y) * scale,
			(edge1.z * delta2.y - edge2.z * delta1.y) * scale,
		},
		bitangent = {
			(edge2.x * delta1.x - edge1.x * delta2.x) * scale,
			(edge2.y * delta1.x - edge1.y * delta2.x) * scale,
			(edge2.z * delta1.x - edge1.z * delta2.x) * scale,
		},
	}
}

@(private)
fallback_tangent :: proc(normal: vmath.Vec3) -> vmath.Vec3 {
	helper: vmath.Vec3 = abs(normal.y) < 0.99 ? {0, 1, 0} : {1, 0, 0}
	return vmath.normalize(vmath.cross(helper, normal))
}

for_each_triangle :: proc(
	$Accum: typeid,
	indices: []u32,
	body_ctx: ^Accum,
	f: proc(ctx: ^Accum, i0, i1, i2: u32),
) {
	for base := 0; base + 3 <= len(indices); base += 3 {
		f(body_ctx, indices[base], indices[base + 1], indices[base + 2])
	}
}

Obj_Tangent_Accum :: struct {
	mesh:    ^Mesh,
	acc_tan: []vmath.Vec3,
	acc_bit: []vmath.Vec3,
}

@(private = "file")
obj_accumulate_tangents :: proc(ctx: ^Obj_Tangent_Accum, i0, i1, i2: u32) {
	mesh := ctx.mesh
	pair := triangle_tangents(
		mesh.positions[i0],
		mesh.positions[i1],
		mesh.positions[i2],
		mesh.uvs[i0],
		mesh.uvs[i1],
		mesh.uvs[i2],
	)
	for target in ([3]int{int(i0), int(i1), int(i2)}) {
		ctx.acc_tan[target] = ctx.acc_tan[target] + pair.direction
		ctx.acc_bit[target] = ctx.acc_bit[target] + pair.bitangent
	}
}

compute_tangent_frames :: proc(mesh: ^Mesh) {
	vertex_count := len(mesh.positions)
	acc_tan := make([]vmath.Vec3, vertex_count, context.temp_allocator)
	acc_bit := make([]vmath.Vec3, vertex_count, context.temp_allocator)
	accum := Obj_Tangent_Accum {
		mesh    = mesh,
		acc_tan = acc_tan,
		acc_bit = acc_bit,
	}

	for_each_triangle(Obj_Tangent_Accum, mesh.indices[:], &accum, obj_accumulate_tangents)
	clear(&mesh.tangents)
	for vertex in 0 ..< vertex_count {
		normal := mesh.normals[vertex]
		projection := vmath.dot(normal, acc_tan[vertex])
		tangent := acc_tan[vertex] - normal * projection
		if vmath.length_squared(tangent) == 0 {
			tangent = fallback_tangent(normal)
		} else {
			tangent = vmath.normalize(tangent)
		}

		handedness: f32 = 1
		if vmath.dot(vmath.cross(normal, tangent), acc_bit[vertex]) < 0 {
			handedness = -1
		}
		append(&mesh.tangents, vmath.Vec4{tangent.x, tangent.y, tangent.z, handedness})
	}
}

// Parses OBJ text into a mesh. The caller owns the returned mesh and must
// call mesh_destroy.
parse_obj :: proc(
	content: string,
	allocator := context.allocator,
) -> (
	mesh: Mesh,
	err: asset.Error,
) {
	built: Mesh
	built.arena = new(vmem.Arena)
	if arena_err := vmem.arena_init_growing(built.arena); arena_err != nil {
		free(built.arena)
		return {}, asset.fail(.Mesh, .AllocationFailed, "no memory arena for the mesh: %v", arena_err)
	}

	built.arena_owned = true
	err = parse_obj_into(content, &built, vmem.arena_allocator(built.arena))
	if err != .None {
		destroy(&built)
		return {}, err
	}
	return built, .None
}

@(private = "file")
parse_obj_into :: proc(content: string, mesh: ^Mesh, allocator: mem.Allocator) -> asset.Error {
	context.allocator = allocator
	source_positions: [dynamic]vmath.Vec3
	source_normals: [dynamic]vmath.Vec3
	source_uvs: [dynamic]vmath.Vec2

	defer delete(source_positions)
	defer delete(source_normals)
	defer delete(source_uvs)

	unified := make(map[Obj_Vertex_Key]u32)
	defer delete(unified)

	get_unified_index :: proc(
		raw: Raw_Face_Index,
		mesh: ^Mesh,
		unified: ^map[Obj_Vertex_Key]u32,
		source_positions, source_normals: []vmath.Vec3,
		source_uvs: []vmath.Vec2,
	) -> (
		u32,
		asset.Error,
	) {
		position, p_err := resolve_obj_index(raw.position, len(source_positions))
		uv, u_err := resolve_obj_index(raw.uv, len(source_uvs))
		normal, n_err := resolve_obj_index(raw.normal, len(source_normals))
		if p_err != .None || u_err != .None || n_err != .None {
			return 0, asset.fail(
				.Mesh,
				.IndexOutOfBounds,
				"face corner %d/%d/%d is out of range, the file has %d positions, %d uvs and %d normals so far",
				raw.position,
				raw.uv,
				raw.normal,
				len(source_positions),
				len(source_uvs),
				len(source_normals),
			)
		}

		key := Obj_Vertex_Key{position, uv, normal}
		if found, ok := unified[key]; ok {
			return found, .None
		}
		if len(mesh.positions) >= int(max(u32)) {
			return 0, asset.fail(
				.Mesh,
				.AllocationFailed,
				"mesh has %d different vertices, at most %d fit 32-bit indices",
				len(mesh.positions),
				max(u32),
			)
		}

		index := u32(len(mesh.positions))
		unified[key] = index
		append(&mesh.positions, source_positions[position])
		append(&mesh.uvs, source_uvs[uv])
		append(&mesh.normals, source_normals[normal])
		return index, .None
	}

	rest := content
	ignored: string
	for line, ok := manifest.next_line(&rest); ok; line, ok = manifest.next_line(&rest) {
		tokens := strings.fields_proc(line, is_obj_space, context.temp_allocator)
		keyword := tokens[0]
		args := tokens[1:]
		switch keyword {
		case "v":
			if len(args) < 3 {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"position has %d numbers, 3 are needed: %q",
					len(args),
					line,
				)
			}

			x, x_ok := parse_obj_float(args[0])
			y, y_ok := parse_obj_float(args[1])
			z, z_ok := parse_obj_float(args[2])
			if !x_ok || !y_ok || !z_ok {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"position needs 3 finite numbers: %q",
					line,
				)
			}
			append(&source_positions, vmath.Vec3{x, y, z})
		case "vt":
			if len(args) < 2 {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"texture coordinate has %d numbers, 2 are needed: %q",
					len(args),
					line,
				)
			}

			u, u_ok := parse_obj_float(args[0])
			v, v_ok := parse_obj_float(args[1])
			if !u_ok || !v_ok {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"texture coordinate needs 2 finite numbers: %q",
					line,
				)
			}
			append(&source_uvs, vmath.Vec2{u, v})
		case "vn":
			if len(args) < 3 {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"normal has %d numbers, 3 are needed: %q",
					len(args),
					line,
				)
			}

			x, x_ok := parse_obj_float(args[0])
			y, y_ok := parse_obj_float(args[1])
			z, z_ok := parse_obj_float(args[2])
			if !x_ok || !y_ok || !z_ok {
				return asset.fail(
					.Mesh,
					.MalformedVertex,
					"normal needs 3 finite numbers: %q",
					line,
				)
			}
			append(&source_normals, vmath.Vec3{x, y, z})
		case "f":
			face: [dynamic]u32
			defer delete(face)
			for token in args {
				raw, raw_err := parse_face_index(token)
				if raw_err != .None {
					logs.debug(.Mesh, "in line %q", line)
					return raw_err
				}

				unified_index, unified_err := get_unified_index(
					raw,
					mesh,
					&unified,
					source_positions[:],
					source_normals[:],
					source_uvs[:],
				)
				if unified_err != .None {
					logs.debug(.Mesh, "in line %q", line)
					return unified_err
				}
				append(&face, unified_index)
			}
			if len(face) < 3 {
				return asset.fail(
					.Mesh,
					.MalformedFace,
					"face has %d corners, at least 3 are needed: %q",
					len(face),
					line,
				)
			}
			for index in 1 ..< len(face) - 1 {
				append(&mesh.indices, face[0], face[index], face[index + 1])
			}
		case:
			if ignored == "" {
				ignored = keyword
			}
		}
	}
	if len(mesh.indices) == 0 {
		return asset.fail(
			.Mesh,
			.EmptyMesh,
			"no faces among %d positions, %d uvs and %d normals",
			len(source_positions),
			len(source_uvs),
			len(source_normals),
		)
	}

	if ignored != "" {
		logs.debug(.Mesh, "some statements are not supported and were ignored, first %q", ignored)
	}
	compute_tangent_frames(mesh)
	return .None
}

load_obj :: proc(path: string, allocator := context.allocator) -> (mesh: Mesh, err: asset.Error) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, asset.fail(.Mesh, .FileNotFound, "cannot read %q: %v", path, read_err)
	}

	defer delete(data, allocator)
	start := time.tick_now()
	mesh, err = parse_obj(string(data), allocator)
	if err != .None {
		logs.debug(.Mesh, "in %q", path)
		return mesh, err
	}

	logs.debug(
		.Mesh,
		"%q: %d KB, %d vertices, %d triangles in %.1f ms",
		path,
		len(data) / 1024,
		len(mesh.positions),
		len(mesh.indices) / 3,
		time.duration_milliseconds(time.tick_since(start)),
	)
	return mesh, .None
}
