package pbr

import "core:math"
import "core:strconv"
import "core:strings"
import "src:vmath"

Material_Parse_Error :: enum {
	None,
	Empty,
	Malformed,
}

// Splits off the first space/tab-delimited token; `rest` is trimmed.
@(private = "file")
split_token :: proc(text: string) -> (token: string, rest: string) {
	if index := strings.index_any(text, " \t"); index >= 0 {
		return text[:index], trim_text_line(text[index + 1:])
	}
	return text, ""
}

parse_material_float :: proc(token: string) -> (value: f32, err: Material_Parse_Error) {
	if len(token) == 0 || token[0] == '+' {
		return 0, .Malformed
	}

	parsed, ok := strconv.parse_f32(token)
	if !ok || math.is_nan(parsed) || math.is_inf(parsed) {
		return 0, .Malformed
	}
	return parsed, .None
}

parse_material_buffer :: proc(source: string) -> (material: Material, err: Material_Parse_Error) {
	material = material_default()
	saw_any := false
	rest := source
	for line, ok := next_text_line(&rest); ok; line, ok = next_text_line(&rest) {
		keyword, payload := split_token(line)
		switch keyword {
		case "base_color":
			channels: [3]f32
			remaining := payload
			for index in 0 ..< 3 {
				if len(remaining) == 0 {
					return material, .Malformed
				}

				token, after := split_token(remaining)
				value, value_err := parse_material_float(token)
				if value_err != .None {
					return material, value_err
				}

				channels[index] = value
				remaining = after
			}
			if len(remaining) != 0 {
				return material, .Malformed
			}

			material.base_color = {
				vmath.saturate(channels[0]),
				vmath.saturate(channels[1]),
				vmath.saturate(channels[2]),
			}
			saw_any = true
		case "metallic", "roughness", "clearcoat", "clearcoat_roughness":
			if len(payload) == 0 || strings.index_any(payload, " \t") >= 0 {
				return material, .Malformed
			}

			value, value_err := parse_material_float(payload)
			if value_err != .None {
				return material, value_err
			}
			switch keyword {
			case "metallic":
				material.metallic = vmath.saturate(value)
			case "roughness":
				material.perceptual_roughness = vmath.saturate(value)
			case "clearcoat":
				material.clearcoat = vmath.saturate(value)
			case:
				material.clearcoat_roughness = vmath.saturate(value)
			}
			saw_any = true
		case:
			return material, .Malformed
		}
	}
	if !saw_any {
		return material, .Empty
	}
	return material, .None
}
