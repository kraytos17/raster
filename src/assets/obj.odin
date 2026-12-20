package assets

import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "src:vmath"

Mesh :: struct {
	positions: [dynamic]vmath.Vec3f,
	normals:   [dynamic]vmath.Vec3f,
	uvs:       [dynamic]vmath.Vec2f,
	uv1s:      [dynamic]vmath.Vec2f,
	tangents:  [dynamic]vmath.Vec4f, // xyz tangent, w handedness (+1 / -1)
	colors:    [dynamic]vmath.Vec4f,
	indices:   [dynamic]u32,
}

mesh_destroy :: proc(mesh: ^Mesh) {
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

// Validates the from_chars(general) float token shape, then parses.
@(private = "file")
parse_obj_float :: proc(token: string) -> (value: f32, ok: bool) {
	body := token
	if strings.has_prefix(body, "-") {
		body = body[1:]
	}
	if body == "" || strings.has_prefix(body, "+") {
		return 0, false
	}

	lower := strings.to_lower(body, context.temp_allocator)
	if lower == "inf" || lower == "infinity" || lower == "nan" {
		return strconv.parse_f32(token)
	}
	for r in body {
		switch r {
		case '0' ..= '9', '.', 'e', 'E', '+', '-':
		case:
			return 0, false
		}
	}
	return strconv.parse_f32(token)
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
parse_face_index :: proc(token: string) -> (raw: Raw_Face_Index, err: Asset_Error) {
	first := strings.index_byte(token, '/')
	if first < 0 {
		return {}, .UnsupportedFaceIndex
	}

	rest := token[first + 1:]
	second_rel := strings.index_byte(rest, '/')
	if second_rel < 0 {
		return {}, .UnsupportedFaceIndex
	}

	second := first + 1 + second_rel
	// Empty UV or empty normal, or a third slash, is unsupported.
	if second == first + 1 ||
	   second + 1 >= len(token) ||
	   strings.index_byte(token[second + 1:], '/') >= 0 {
		return {}, .UnsupportedFaceIndex
	}

	position, p_ok := parse_obj_integer(token[:first])
	uv, u_ok := parse_obj_integer(token[first + 1:second])
	normal, n_ok := parse_obj_integer(token[second + 1:])
	if !p_ok || !u_ok || !n_ok {
		return {}, .MalformedFace
	}
	return Raw_Face_Index{position, uv, normal}, .None
}

@(private = "file")
resolve_obj_index :: proc(index: i32, count: int) -> (resolved: u32, err: Asset_Error) {
	signed_count := i64(count)
	signed_index := i64(index)
	position := index > 0 ? signed_index - 1 : signed_count + signed_index
	if position < 0 || position >= signed_count || position > i64(max(u32)) {
		return 0, .IndexOutOfBounds
	}
	return u32(position), .None
}

@(private = "file")
trim_obj :: proc(text: string) -> string {
	return strings.trim(text, " \t\r\n")
}

@(private)
Tangent_Pair :: struct {
	direction, bitangent: vmath.Vec3f,
}

@(private)
triangle_tangents :: proc(p0, p1, p2: vmath.Vec3f, uv0, uv1, uv2: vmath.Vec2f) -> Tangent_Pair {
	edge1 := p1 - p0
	edge2 := p2 - p0
	delta1 := vmath.Vec2f{uv1.x - uv0.x, uv1.y - uv0.y}
	delta2 := vmath.Vec2f{uv2.x - uv0.x, uv2.y - uv0.y}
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
fallback_tangent :: proc(normal: vmath.Vec3f) -> vmath.Vec3f {
	helper: vmath.Vec3f = abs(normal.y) < 0.99 ? {0, 1, 0} : {1, 0, 0}
	return vmath.normalize(vmath.cross(helper, normal))
}

@(private)
compute_tangent_frames :: proc(mesh: ^Mesh) {
	vertex_count := len(mesh.positions)
	acc_tan := make([]vmath.Vec3f, vertex_count, context.temp_allocator)
	acc_bit := make([]vmath.Vec3f, vertex_count, context.temp_allocator)
	for base := 0; base + 3 <= len(mesh.indices); base += 3 {
		i0 := int(mesh.indices[base])
		i1 := int(mesh.indices[base + 1])
		i2 := int(mesh.indices[base + 2])
		pair := triangle_tangents(
			mesh.positions[i0],
			mesh.positions[i1],
			mesh.positions[i2],
			mesh.uvs[i0],
			mesh.uvs[i1],
			mesh.uvs[i2],
		)
		for target in ([3]int{i0, i1, i2}) {
			acc_tan[target] = acc_tan[target] + pair.direction
			acc_bit[target] = acc_bit[target] + pair.bitangent
		}
	}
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
		append(&mesh.tangents, vmath.Vec4f{tangent.x, tangent.y, tangent.z, handedness})
	}
}

// Parses OBJ text into a mesh. The caller owns the returned mesh and must
// call mesh_destroy.
parse_obj_buffer :: proc(
	content: string,
	allocator := context.allocator,
) -> (
	mesh: Mesh,
	err: Asset_Error,
) {
	built: Mesh
	err = parse_obj_into(content, &built, allocator)
	if err != .None {
		mesh_destroy(&built)
		return {}, err
	}
	return built, .None
}

@(private = "file")
parse_obj_into :: proc(content: string, mesh: ^Mesh, allocator: mem.Allocator) -> Asset_Error {
	context.allocator = allocator
	source_positions: [dynamic]vmath.Vec3f
	source_normals: [dynamic]vmath.Vec3f
	source_uvs: [dynamic]vmath.Vec2f

	defer delete(source_positions)
	defer delete(source_normals)
	defer delete(source_uvs)

	unified := make(map[Obj_Vertex_Key]u32)
	defer delete(unified)

	get_unified_index :: proc(
		raw: Raw_Face_Index,
		mesh: ^Mesh,
		unified: ^map[Obj_Vertex_Key]u32,
		source_positions, source_normals: []vmath.Vec3f,
		source_uvs: []vmath.Vec2f,
	) -> (
		u32,
		Asset_Error,
	) {
		position, p_err := resolve_obj_index(raw.position, len(source_positions))
		uv, u_err := resolve_obj_index(raw.uv, len(source_uvs))
		normal, n_err := resolve_obj_index(raw.normal, len(source_normals))
		if p_err != .None || u_err != .None || n_err != .None {
			return 0, .IndexOutOfBounds
		}

		key := Obj_Vertex_Key{position, uv, normal}
		if found, ok := unified[key]; ok {
			return found, .None
		}
		if len(mesh.positions) >= int(max(u32)) {
			return 0, .AllocationFailed
		}

		index := u32(len(mesh.positions))
		unified[key] = index
		append(&mesh.positions, source_positions[position])
		append(&mesh.uvs, source_uvs[uv])
		append(&mesh.normals, source_normals[normal])
		return index, .None
	}

	lines := strings.split_lines(content)
	defer delete(lines)
	for raw_line in lines {
		line := trim_obj(raw_line)
		if line == "" || line[0] == '#' {
			continue
		}
		if hash := strings.index_byte(line, '#'); hash >= 0 {
			line = trim_obj(line[:hash])
		}
		if line == "" {
			continue
		}

		tokens := strings.fields_proc(line, is_obj_space, context.temp_allocator)
		keyword := tokens[0]
		args := tokens[1:]
		switch keyword {
		case "v":
			if len(args) < 3 {
				return .MalformedVertex
			}

			x, x_ok := parse_obj_float(args[0])
			y, y_ok := parse_obj_float(args[1])
			z, z_ok := parse_obj_float(args[2])
			if !x_ok || !y_ok || !z_ok {
				return .MalformedVertex
			}
			append(&source_positions, vmath.Vec3f{x, y, z})
		case "vt":
			if len(args) < 2 {
				return .MalformedVertex
			}

			u, u_ok := parse_obj_float(args[0])
			v, v_ok := parse_obj_float(args[1])
			if !u_ok || !v_ok {
				return .MalformedVertex
			}
			append(&source_uvs, vmath.Vec2f{u, v})
		case "vn":
			if len(args) < 3 {
				return .MalformedVertex
			}

			x, x_ok := parse_obj_float(args[0])
			y, y_ok := parse_obj_float(args[1])
			z, z_ok := parse_obj_float(args[2])
			if !x_ok || !y_ok || !z_ok {
				return .MalformedVertex
			}
			append(&source_normals, vmath.Vec3f{x, y, z})
		case "f":
			face: [dynamic]u32
			defer delete(face)
			for token in args {
				raw, raw_err := parse_face_index(token)
				if raw_err != .None {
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
					return unified_err
				}
				append(&face, unified_index)
			}
			if len(face) < 3 {
				return .MalformedFace
			}
			for index in 1 ..< len(face) - 1 {
				append(&mesh.indices, face[0], face[index], face[index + 1])
			}
		}
	}
	if len(mesh.indices) == 0 {
		return .EmptyMesh
	}

	compute_tangent_frames(mesh)
	return .None
}

load_obj :: proc(path: string, allocator := context.allocator) -> (mesh: Mesh, err: Asset_Error) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(data, allocator)
	return parse_obj_buffer(string(data), allocator)
}
