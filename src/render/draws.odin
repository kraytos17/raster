package render

import "src:camera"
import "src:gltf"
import "src:lod"
import materials "src:material"
import meshes "src:mesh"
import "src:pbr"
import "src:tiled"

// One submesh as a draw: the (possibly simplified) mesh, its bound textures
// and its material, with the frame's overrides applied.
submesh_draw :: proc(
	frame: Frame,
	index: int,
	material: ^materials.Loaded,
	cam: camera.Camera,
	height: int,
) -> tiled.Draw {
	mesh := &frame.submeshes[index].mesh
	draw := tiled.Draw {
		mesh     = mesh,
		material = material.factors,
	}
	if frame.lod_pixels > 0 && index < len(frame.lods) {
		if level := lod.select(&frame.lods[index], cam, height, frame.lod_pixels); level != nil {
			// The same vertices, fewer triangles.
			simplified := new_clone(mesh^, context.temp_allocator)
			simplified.indices = level.indices
			draw.mesh = simplified
		}
	}

	bind_submesh_textures(material, &draw.textures, frame.white, frame.lights)
	apply_override(&draw, frame, index, material, mesh)
	apply_clay(&draw, frame, material)
	apply_environment(&draw, frame)
	return draw
}

// The frame's own material, when shown for every submesh, brings its
// double-sidedness, tiling and (unless cut out) base override.
@(private = "file")
apply_override :: proc(
	draw: ^tiled.Draw,
	frame: Frame,
	index: int,
	material: ^materials.Loaded,
	mesh: ^meshes.Mesh,
) {
	if material == frame.material && material != nil {
		own, _ := gltf.variant_material(&frame.submeshes[index], frame.variant_index)
		draw.material.double_sided = own.factors.double_sided
		if len(mesh.tangents) != len(mesh.positions) {
			draw.textures.slots[.Normal] = nil
		}
		if material.tiling > 0 && index < len(frame.repeats) {
			scale := material.tiling * frame.repeats[index]
			tiled_uv := pbr.Uv_Transform {
				scale = {scale, scale},
			}
			tiling_slots := pbr.Texture_Slots {
				.Base_Color,
				.Metallic_Roughness,
				.Normal,
				.Occlusion,
			}
			for slot in tiling_slots {
				draw.material.transforms[slot] = tiled_uv
			}
		}
	}
	// A cut-out keeps its own picture, whose alpha is its shape.
	if frame.base_override != nil && material.factors.alpha_mode != .Mask {
		draw.textures.slots[.Base_Color] = frame.base_override
		draw.material.base_color = {1, 1, 1}
	}
}

@(private = "file")
apply_clay :: proc(draw: ^tiled.Draw, frame: Frame, material: ^materials.Loaded) {
	if frame.clay {
		clay := pbr.material_default()
		clay.perceptual_roughness = 0.55
		clay.base_color = {0.72, 0.72, 0.74}
		clay.double_sided = material.factors.double_sided
		draw.material = clay
		draw.textures = {
			slots = #partial{
				.Base_Color = frame.white,
				.Normal = draw.textures.slots[.Normal],
				.Occlusion = draw.textures.slots[.Occlusion],
			},
			lights = frame.lights,
		}
	}
}

@(private = "file")
apply_environment :: proc(draw: ^tiled.Draw, frame: Frame) {
	if frame.environment != nil {
		draw.textures.environment = frame.environment
		if frame.openness != nil && len(frame.openness.cells) > 0 {
			draw.textures.openness = frame.openness
		}
		draw.material.env_specular_scale = 1
	}
}
