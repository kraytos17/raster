package gltf

import "core:encoding/json"
import "src:asset"
import "src:logs"
import "src:vmath"

@(private)
camera_node_search :: proc(
	state: ^Build_State,
	nodes: json.Array,
	node_index: int,
	depth: int,
	out: ^Authored_Camera,
) -> (
	found: bool,
	err: asset.Error,
) {
	if depth > 128 {
		return false, .None
	}

	node, node_err := object_at(nodes, node_index)
	if node_err != .None {
		return false, node_err
	}

	camera_index, cam_err := int_field(node, "camera", -1)
	if cam_err != .None {
		return false, cam_err
	}
	if camera_index >= 0 {
		defer if err != .None {
			logs.debug(.Gltf, "in camera %d of node %d", camera_index, node_index)
		}
		doc := state.doc
		cameras, cameras_err := array_field(doc.root, "cameras")
		if cameras_err != .None {
			return false, cameras_err
		}

		cam_obj, cam_obj_err := object_at(cameras, camera_index)
		if cam_obj_err != .None {
			return false, cam_obj_err
		}

		type_value, has_type := field(cam_obj, "type")
		type_name, type_ok := type_value.(json.String)
		if !has_type || !type_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: type is %s, it must be a string",
				camera_index,
				kind_name(type_value),
			)
		}
		if type_name == "orthographic" {
			logs.warn(
				.Gltf,
				"camera %d is orthographic, which is not supported, the default view is used",
				camera_index,
			)
			return true, .None
		}
		if type_name != "perspective" {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: type is %q, allowed are perspective and orthographic",
				camera_index,
				type_name,
			)
		}

		persp_value, has_persp := field(cam_obj, "perspective")
		persp_obj, persp_ok := as_object(persp_value)
		if !has_persp || !persp_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: perspective is %s, it must be an object",
				camera_index,
				kind_name(persp_value),
			)
		}

		yfov, yfov_err := factor_number(persp_obj, "yfov", 0)
		if yfov_err != .None {
			return false, yfov_err
		}
		if yfov <= 0 {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: yfov is %v radians or missing, it must be above 0",
				camera_index,
				yfov,
			)
		}

		znear, znear_err := factor_number(persp_obj, "znear", 0)
		if znear_err != .None {
			return false, znear_err
		}
		if znear < 0 {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: znear is %v, allowed is 0 or more",
				camera_index,
				znear,
			)
		}

		zfar, zfar_err := factor_number(persp_obj, "zfar", 0)
		if zfar_err != .None {
			return false, zfar_err
		}
		if zfar < 0 {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: zfar is %v, allowed is 0 or more",
				camera_index,
				zfar,
			)
		}

		world := state.node_worlds[node_index]
		fwd := vmath.mul_mat_vec(world, {0, 0, -1, 0})
		if fwd.x * fwd.x + fwd.y * fwd.y + fwd.z * fwd.z == 0 {
			logs.warn(
				.Gltf,
				"camera %d: node %d is scaled to zero, the default view is used",
				camera_index,
				node_index,
			)
			return true, .None
		}

		out.position = {world[3][0], world[3][1], world[3][2]}
		out.forward = vmath.normalize({fwd.x, fwd.y, fwd.z})
		out.fov_y = f32(yfov)
		out.near = f32(znear)
		out.far = f32(zfar)
		return true, .None
	}
	if children_value, present := field(node, "children"); present {
		children, children_ok := as_array(children_value)
		if !children_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: children is %s, it must be an array",
				node_index,
				kind_name(children_value),
			)
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return false, asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: a child is %s (numeric value %v), it must be a whole node index",
					node_index,
					kind_name(child_value),
					float(child_value) or_else 0,
				)
			}

			child_found, child_err := camera_node_search(state, nodes, child_index, depth + 1, out)
			if child_err != .None {
				return false, child_err
			}
			if child_found {
				return true, .None
			}
		}
	}
	return false, .None
}

@(private)
extract_authored_camera :: proc(
	state: ^Build_State,
	roots: json.Array,
	out: ^Authored_Camera,
) -> asset.Error {
	nodes, nodes_err := array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}
	for root_value in roots {
		root_index, root_ok := gltf_int(root_value)
		if !root_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"scene nodes: an entry is %s (numeric value %v), it must be a whole node index",
				kind_name(root_value),
				float(root_value) or_else 0,
			)
		}

		found, search_err := camera_node_search(state, nodes, root_index, 0, out)
		if search_err != .None {
			return search_err
		}
		if found {
			logs.debug(.Gltf, "found a camera under root node %d", root_index)
			return .None
		}
	}
	return .None
}

@(private)
light_node_search :: proc(
	state: ^Build_State,
	nodes: json.Array,
	lights_array: json.Array,
	node_index: int,
	depth: int,
	out: ^[dynamic]Light,
) -> (
	err: asset.Error,
) {
	if depth > 128 {
		return .None
	}

	node, node_err := object_at(nodes, node_index)
	if node_err != .None {
		return node_err
	}
	if ext_value, has_ext := field(node, "extensions"); has_ext {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: extensions is %s, it must be an object",
				node_index,
				kind_name(ext_value),
			)
		}
		if pl_value, has_pl := field(ext_obj, "KHR_lights_punctual"); has_pl {
			pl_obj, pl_ok := as_object(pl_value)
			if !pl_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: KHR_lights_punctual is %s, it must be an object",
					node_index,
					kind_name(pl_value),
				)
			}

			light_index, light_err := int_field(pl_obj, "light", -1)
			if light_err != .None {
				return light_err
			}
			if light_index >= 0 {
				defer if err != .None {
					logs.debug(.Gltf, "in light %d of node %d", light_index, node_index)
				}
				light_obj, light_obj_err := object_at(lights_array, light_index)
				if light_obj_err != .None {
					return light_obj_err
				}

				type_value, has_type := field(light_obj, "type")
				type_name, type_ok := type_value.(json.String)
				if !has_type || !type_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: type is %s, it must be a string",
						light_index,
						kind_name(type_value),
					)
				}

				light: Light
				switch type_name {
				case "directional":
					light.kind = .Directional
				case "point":
					light.kind = .Point
				case "spot":
					light.kind = .Spot
				case:
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: type is %q, allowed are directional, point and spot",
						light_index,
						type_name,
					)
				}

				light.color = {1, 1, 1}
				if color_value, has_color := field(light_obj, "color"); has_color {
					color_factor, color_ok := as_array(color_value)
					if !color_ok || len(color_factor) != 3 {
						return asset.fail(
							.Gltf,
							.MalformedGltf,
							"light %d: color is %s with %d entries, it must be an array of 3 numbers",
							light_index,
							kind_name(color_value),
							len(color_factor),
						)
					}

					channels: [3]f64
					for index in 0 ..< 3 {
						number, num_ok := float(color_factor[index])
						if !num_ok {
							return asset.fail(
								.Gltf,
								.MalformedGltf,
								"light %d: color entry %d is %s, it must be a number",
								light_index,
								index,
								kind_name(color_factor[index]),
							)
						}
						if number < 0 || number > 1 {
							logs.debug(
								.Gltf,
								"light %d: color entry %d is %v, clamped to 0 to 1",
								light_index,
								index,
								number,
							)
						}
						channels[index] = number
					}
					light.color = {
						vmath.saturate(f32(channels[0])),
						vmath.saturate(f32(channels[1])),
						vmath.saturate(f32(channels[2])),
					}
				}

				intensity, intensity_err := factor_number(light_obj, "intensity", 1)
				if intensity_err != .None {
					return intensity_err
				}
				if intensity < 0 {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: intensity is %v, allowed is 0 or more",
						light_index,
						intensity,
					)
				}

				light.intensity = f32(intensity)
				range_value, range_err := factor_number(light_obj, "range", 0)
				if range_err != .None {
					return range_err
				}
				if range_value < 0 {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: range is %v, allowed is 0 or more",
						light_index,
						range_value,
					)
				}
				if light.kind != .Directional {
					light.range = f32(range_value)
				}
				if light.kind == .Spot {
					// The extension's defaults: no inner cone, 45 degrees outer.
					light.inner_cone = 0
					light.outer_cone = 0.7853982
					if spot_value, has_spot := field(light_obj, "spot"); has_spot {
						spot_obj, spot_ok := as_object(spot_value)
						if !spot_ok {
							return asset.fail(
								.Gltf,
								.MalformedGltf,
								"light %d: spot is %s, it must be an object",
								light_index,
								kind_name(spot_value),
							)
						}

						inner, inner_err := factor_number(spot_obj, "innerConeAngle", 0)
						if inner_err != .None {
							return inner_err
						}

						outer, outer_err := factor_number(spot_obj, "outerConeAngle", 0.7853982)
						if outer_err != .None {
							return outer_err
						}
						if inner < 0 || outer < inner || outer > 1.5707963 {
							return asset.fail(
								.Gltf,
								.MalformedGltf,
								"light %d: cone angles inner %v, outer %v radians; allowed is 0 <= inner <= outer <= 1.5708",
								light_index,
								inner,
								outer,
							)
						}

						light.inner_cone = f32(inner)
						light.outer_cone = f32(outer)
					}
				}

				world := state.node_worlds[node_index]
				light.position = {world[3][0], world[3][1], world[3][2]}
				fwd := vmath.mul_mat_vec(world, {0, 0, -1, 0})
				fwd_vec := vmath.Vec3{fwd.x, fwd.y, fwd.z}
				light.direction =
					vmath.length_squared(fwd_vec) > 0 ? vmath.normalize(fwd_vec) : vmath.Vec3{0, 0, -1}
				if light.kind != .Point && vmath.length_squared(fwd_vec) == 0 {
					logs.warn(
						.Gltf,
						"light %d: node %d is scaled to zero, the light points along -Z",
						light_index,
						node_index,
					)
				}
				append(out, light)
			}
		}
	}
	if children_value, present := field(node, "children"); present {
		children, children_ok := as_array(children_value)
		if !children_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: children is %s, it must be an array",
				node_index,
				kind_name(children_value),
			)
		}
		for child_value in children {
			child_index, child_ok := gltf_int(child_value)
			if !child_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: a child is %s (numeric value %v), it must be a whole node index",
					node_index,
					kind_name(child_value),
					float(child_value) or_else 0,
				)
			}

			child_err := light_node_search(state, nodes, lights_array, child_index, depth + 1, out)
			if child_err != .None {
				return child_err
			}
		}
	}
	return .None
}

@(private)
collect_lights :: proc(
	state: ^Build_State,
	roots: json.Array,
	out: ^[dynamic]Light,
) -> asset.Error {
	nodes, nodes_err := array_field(state.doc.root, "nodes")
	if nodes_err != .None {
		return nodes_err
	}

	lights_array: json.Array
	if ext_value, has_ext := field(state.doc.root, "extensions"); has_ext {
		ext_obj, ext_ok := as_object(ext_value)
		if !ext_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"root extensions is %s, it must be an object",
				kind_name(ext_value),
			)
		}
		if pl_value, has_pl := field(ext_obj, "KHR_lights_punctual"); has_pl {
			pl_obj, pl_ok := as_object(pl_value)
			if !pl_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"root KHR_lights_punctual is %s, it must be an object",
					kind_name(pl_value),
				)
			}
			if lights_value, has_lights := field(pl_obj, "lights"); has_lights {
				arr, arr_ok := as_array(lights_value)
				if !arr_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"KHR_lights_punctual: lights is %s, it must be an array",
						kind_name(lights_value),
					)
				}
				lights_array = arr
			}
		}
	}
	for root_value in roots {
		root_index, root_ok := gltf_int(root_value)
		if !root_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"scene nodes: an entry is %s (numeric value %v), it must be a whole node index",
				kind_name(root_value),
				float(root_value) or_else 0,
			)
		}

		search_err := light_node_search(state, nodes, lights_array, root_index, 0, out)
		if search_err != .None {
			return search_err
		}
	}
	logs.debug(.Gltf, "%d lights placed, %d defined in the file", len(out), len(lights_array))
	return .None
}
