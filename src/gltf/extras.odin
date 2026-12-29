package gltf

import "core:encoding/json"
import "core:slice"
import "src:asset"
import "src:gltf/document"
import "src:logs"
import "src:pbr"
import "src:vmath"

@(private, rodata)
LIGHT_KIND_NAMES := [pbr.Light_Kind]string {
	.Directional = "directional",
	.Point       = "point",
	.Spot        = "spot",
}

@(private)
walk_nodes :: proc(
	state: ^Build_State,
	nodes: json.Array,
	node_index: int,
	depth: int,
	visit: proc(
		state: ^Build_State,
		node: json.Object,
		node_index: int,
		ctx: rawptr,
	) -> (
		stop: bool,
		err: asset.Error,
	),
	ctx: rawptr,
) -> (
	stop: bool,
	err: asset.Error,
) {
	if depth > 128 {
		return false, .None
	}

	node := document.object_at(nodes, node_index) or_return
	stop, err = visit(state, node, node_index, ctx)
	if err != .None || stop {
		return stop, err
	}
	if children_value, present := node["children"]; present {
		children, children_ok := (children_value).(json.Array)
		if !children_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: children is %s, it must be an array",
				node_index,
				document.kind_name(children_value),
			)
		}
		for child_value in children {
			child_index, child_ok := document.gltf_int(child_value)
			if !child_ok {
				return false, asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: a child is %s (numeric value %v), it must be a whole node index",
					node_index,
					document.kind_name(child_value),
					document.float(child_value) or_else 0,
				)
			}

			stop, err = walk_nodes(state, nodes, child_index, depth + 1, visit, ctx)
			if err != .None || stop {
				return stop, err
			}
		}
	}
	return false, .None
}

@(private)
visit_camera :: proc(
	state: ^Build_State,
	node: json.Object,
	node_index: int,
	ctx: rawptr,
) -> (
	stop: bool,
	err: asset.Error,
) {
	out := (^Authored_Camera)(ctx)

	camera_index := document.int_field(node, "camera", -1) or_return
	if camera_index >= 0 {
		defer if err != .None {
			logs.debug(.Gltf, "in camera %d of node %d", camera_index, node_index)
		}
		doc := state.doc
		cameras := document.array_field(doc.root, "cameras") or_return

		cam_obj := document.object_at(cameras, camera_index) or_return

		type_value, has_type := cam_obj["type"]
		type_name, type_ok := type_value.(json.String)
		if !has_type || !type_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: type is %s, it must be a string",
				camera_index,
				document.kind_name(type_value),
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

		persp_value, has_persp := cam_obj["perspective"]
		persp_obj, persp_ok := (persp_value).(json.Object)
		if !has_persp || !persp_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: perspective is %s, it must be an object",
				camera_index,
				document.kind_name(persp_value),
			)
		}

		yfov := document.factor_number(persp_obj, "yfov", 0) or_return
		if yfov <= 0 {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: yfov is %v radians or missing, it must be above 0",
				camera_index,
				yfov,
			)
		}

		znear := document.factor_number(persp_obj, "znear", 0) or_return
		if znear < 0 {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"camera %d: znear is %v, allowed is 0 or more",
				camera_index,
				znear,
			)
		}

		zfar := document.factor_number(persp_obj, "zfar", 0) or_return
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
	return false, .None
}

@(private)
extract_authored_camera :: proc(
	state: ^Build_State,
	roots: json.Array,
	out: ^Authored_Camera,
) -> asset.Error {
	nodes := state_nodes(state) or_return
	for root_value in roots {
		root_index, root_ok := document.gltf_int(root_value)
		if !root_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"scene nodes: an entry is %s (numeric value %v), it must be a whole node index",
				document.kind_name(root_value),
				document.float(root_value) or_else 0,
			)
		}

		found := walk_nodes(state, nodes, root_index, 0, visit_camera, out) or_return
		if found {
			logs.debug(.Gltf, "found a camera under root node %d", root_index)
			return .None
		}
	}
	return .None
}


@(private)
Light_Search :: struct {
	array: json.Array,
	out:   ^[dynamic]Light,
}

@(private)
visit_light :: proc(
	state: ^Build_State,
	node: json.Object,
	node_index: int,
	ctx: rawptr,
) -> (
	stop: bool,
	err: asset.Error,
) {
	search := (^Light_Search)(ctx)

	if ext_value, has_ext := node["extensions"]; has_ext {
		ext_obj, ext_ok := (ext_value).(json.Object)
		if !ext_ok {
			return false, asset.fail(
				.Gltf,
				.MalformedGltf,
				"node %d: extensions is %s, it must be an object",
				node_index,
				document.kind_name(ext_value),
			)
		}
		if pl_value, has_pl := ext_obj["KHR_lights_punctual"]; has_pl {
			pl_obj, pl_ok := (pl_value).(json.Object)
			if !pl_ok {
				return false, asset.fail(
					.Gltf,
					.MalformedGltf,
					"node %d: KHR_lights_punctual is %s, it must be an object",
					node_index,
					document.kind_name(pl_value),
				)
			}

			light_index := document.int_field(pl_obj, "light", -1) or_return
			if light_index >= 0 {
				defer if err != .None {
					logs.debug(.Gltf, "in light %d of node %d", light_index, node_index)
				}
				light_obj := document.object_at(search.array, light_index) or_return

				type_value, has_type := light_obj["type"]
				type_name, type_ok := type_value.(json.String)
				if !has_type || !type_ok {
					return false, asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: type is %s, it must be a string",
						light_index,
						document.kind_name(type_value),
					)
				}

				light: Light
				if kind_index, kind_found := document.name_value(
					slice.enumerated_array(&LIGHT_KIND_NAMES),
					string(type_name),
				); kind_found {
					light.kind = pbr.Light_Kind(kind_index)
				} else {
					return false, asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: type is %q, allowed are directional, point and spot",
						light_index,
						type_name,
					)
				}

				light.color = {1, 1, 1}
				if color_value, has_color := light_obj["color"]; has_color {
					color_factor, color_ok := (color_value).(json.Array)
					if !color_ok || len(color_factor) != 3 {
						return false, asset.fail(
							.Gltf,
							.MalformedGltf,
							"light %d: color is %s with %d entries, it must be an array of 3 numbers",
							light_index,
							document.kind_name(color_value),
							len(color_factor),
						)
					}

					channels: [3]f64
					for index in 0 ..< 3 {
						number, num_ok := document.float(color_factor[index])
						if !num_ok {
							return false, asset.fail(
								.Gltf,
								.MalformedGltf,
								"light %d: color entry %d is %s, it must be a number",
								light_index,
								index,
								document.kind_name(color_factor[index]),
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

				intensity := document.factor_number(light_obj, "intensity", 1) or_return
				if intensity < 0 {
					return false, asset.fail(
						.Gltf,
						.MalformedGltf,
						"light %d: intensity is %v, allowed is 0 or more",
						light_index,
						intensity,
					)
				}

				light.intensity = f32(intensity)
				range_value := document.factor_number(light_obj, "range", 0) or_return
				if range_value < 0 {
					return false, asset.fail(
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
					if spot_value, has_spot := light_obj["spot"]; has_spot {
						spot_obj, spot_ok := (spot_value).(json.Object)
						if !spot_ok {
							return false, asset.fail(
								.Gltf,
								.MalformedGltf,
								"light %d: spot is %s, it must be an object",
								light_index,
								document.kind_name(spot_value),
							)
						}

						inner := document.factor_number(spot_obj, "innerConeAngle", 0) or_return

						outer := document.factor_number(
							spot_obj,
							"outerConeAngle",
							0.7853982,
						) or_return
						if inner < 0 || outer < inner || outer > 1.5707963 {
							return false, asset.fail(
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
				append(search.out, light)
			}
		}
	}
	return false, .None
}

@(private)
collect_lights :: proc(
	state: ^Build_State,
	roots: json.Array,
	out: ^[dynamic]Light,
) -> asset.Error {
	nodes := state_nodes(state) or_return

	lights_array: json.Array
	if ext_value, has_ext := state.doc.root["extensions"]; has_ext {
		ext_obj, ext_ok := (ext_value).(json.Object)
		if !ext_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"root extensions is %s, it must be an object",
				document.kind_name(ext_value),
			)
		}
		if pl_value, has_pl := ext_obj["KHR_lights_punctual"]; has_pl {
			pl_obj, pl_ok := (pl_value).(json.Object)
			if !pl_ok {
				return asset.fail(
					.Gltf,
					.MalformedGltf,
					"root KHR_lights_punctual is %s, it must be an object",
					document.kind_name(pl_value),
				)
			}
			if lights_value, has_lights := pl_obj["lights"]; has_lights {
				arr, arr_ok := (lights_value).(json.Array)
				if !arr_ok {
					return asset.fail(
						.Gltf,
						.MalformedGltf,
						"KHR_lights_punctual: lights is %s, it must be an array",
						document.kind_name(lights_value),
					)
				}
				lights_array = arr
			}
		}
	}
	search_ctx := Light_Search {
		array = lights_array,
		out   = out,
	}
	for root_value in roots {
		root_index, root_ok := document.gltf_int(root_value)
		if !root_ok {
			return asset.fail(
				.Gltf,
				.MalformedGltf,
				"scene nodes: an entry is %s (numeric value %v), it must be a whole node index",
				document.kind_name(root_value),
				document.float(root_value) or_else 0,
			)
		}

		_, search_err := walk_nodes(state, nodes, root_index, 0, visit_light, &search_ctx)
		if search_err != .None {
			return search_err
		}
	}
	logs.debug(.Gltf, "%d lights placed, %d defined in the file", len(out), len(lights_array))
	return .None
}
