package gltf

// Animation playback over the static bake: bind-pose arrays and skin
// indices/weights live on each Submesh, whose parts list the vertex ranges
// that move. A Skin_Rig poses one skin, or with no joints whole nodes; all
// rigs of a document share the hierarchy and animations. apply_animation
// rewrites bind -> mesh in place per frame.

import "core:math"
import materials "src:material"
import "src:mesh"
import "src:vmath"

Anim_Path :: enum {
	Translation,
	Rotation,
	Scale,
	Weights,
}

Anim_Interpolation :: enum {
	Linear,
	Step,
	CubicSpline,
}

@(private, rodata)
ANIM_PATH_NAMES := [Anim_Path]string{.Translation = "translation", .Rotation = "rotation", .Scale = "scale", .Weights = "weights"}

@(private, rodata)
ANIM_INTERPOLATION_NAMES := [Anim_Interpolation]string{.Linear = "LINEAR", .Step = "STEP", .CubicSpline = "CUBICSPLINE"}

Sampler :: struct {
	times:              []f32,
	output:             []f32,
	components:         int,
	// Weights per key when a weights channel uses this sampler, 0 = none. Kept
	// apart from `components`, which a shared sampler's other channels read.
	weights_components: int,
	interpolation:      Anim_Interpolation,
}

Channel :: struct {
	sampler: int,
	node:    int,
	path:    Anim_Path,
}

Animation :: struct {
	samplers: []Sampler,
	channels: []Channel,
	duration: f32,
}

// Node hierarchy and animations, shared by every rig of a document.
Rig_Shared :: struct {
	parents:    []int,
	rest_t:     []vmath.Vec3,
	rest_r:     []vmath.Vec4,
	rest_s:     []vmath.Vec3,
	rest_local: []vmath.Mat4,
	anims:      []Animation,
	has_anim:   bool,
	refs:       int,
}

Skin_Rig :: struct {
	using shared:    ^Rig_Shared,
	joint_nodes:     []int,
	ibms:            []vmath.Mat4,
	scratch_t:       []vmath.Vec3,
	scratch_r:       []vmath.Vec4,
	scratch_s:       []vmath.Vec3,
	scratch_locals:  []vmath.Mat4,
	scratch_mats:    []vmath.Mat4,
	scratch_path:    []int,
	scratch_weights: []f32,
	cached_time:     f32,
	cached_anim:     int,
	cache_valid:     bool,
	eval_count:      int, // pose evaluations performed (diagnostics/tests)
}

skin_rig_destroy :: proc(rig: ^Skin_Rig) {
	if rig == nil {
		return
	}

	delete(rig.joint_nodes)
	delete(rig.ibms)
	delete(rig.scratch_t)
	delete(rig.scratch_r)
	delete(rig.scratch_s)
	delete(rig.scratch_locals)
	delete(rig.scratch_mats)
	delete(rig.scratch_path)
	delete(rig.scratch_weights)
	if rig.shared != nil {
		rig.shared.refs -= 1
		if rig.shared.refs == 0 {
			delete(rig.parents)
			delete(rig.rest_t)
			delete(rig.rest_r)
			delete(rig.rest_s)
			delete(rig.rest_local)
			for anim in rig.anims {
				for sampler in anim.samplers {
					delete(sampler.times)
					delete(sampler.output)
				}

				delete(anim.samplers)
				delete(anim.channels)
			}
			delete(rig.anims)
			free(rig.shared)
		}
	}
	free(rig)
}

// World matrix of a node in the pose last evaluated.
@(private = "file")
node_world :: proc(rig: ^Skin_Rig, node_index: int) -> vmath.Mat4 {
	depth := 0
	node := node_index
	for node >= 0 && depth < len(rig.scratch_path) && depth < 128 {
		rig.scratch_path[depth] = node
		depth += 1
		node = rig.parents[node]
	}

	world := vmath.IDENTITY
	for k := depth - 1; k >= 0; k -= 1 {
		n := rig.scratch_path[k]
		world = vmath.mul_mat_mat(world, rig.scratch_locals[n])
	}
	return world
}

// Poses the node locals and joint matrices at time `t`, unless they already are.
@(private = "file")
evaluate_pose :: proc(rig: ^Skin_Rig, anim_index: int, t: f32) {
	anim := &rig.anims[anim_index]
	if !rig.cache_valid || rig.cached_time != t || rig.cached_anim != anim_index {
		rig.cached_time = t
		rig.cached_anim = anim_index
		rig.cache_valid = true
		rig.eval_count += 1
		for i in 0 ..< len(rig.scratch_t) {
			rig.scratch_t[i] = rig.rest_t[i]
			rig.scratch_r[i] = rig.rest_r[i]
			rig.scratch_s[i] = rig.rest_s[i]
			rig.scratch_locals[i] = rig.rest_local[i]
		}
		for channel in anim.channels {
			sampler := &anim.samplers[channel.sampler]
			switch channel.path {
			case .Translation:
				v := sample_vec(sampler, t)
				rig.scratch_t[channel.node] = {v.x, v.y, v.z}
			case .Rotation:
				rig.scratch_r[channel.node] = sample_rotation(sampler, t)
			case .Scale:
				v := sample_vec(sampler, t)
				rig.scratch_s[channel.node] = {v.x, v.y, v.z}
			case .Weights:
				continue
			}
			// Recompute after every TRS channel so the last override for a
			// node wins; unanimated nodes keep their exact rest local
			// matrix (including matrix-style nodes above the skeleton).
			// Weights channels never touch locals (their node may be a
			// matrix node, whose local must stay the rest matrix).
			rig.scratch_locals[channel.node] = trs_matrix(
				rig.scratch_t[channel.node],
				rig.scratch_r[channel.node],
				rig.scratch_s[channel.node],
			)
		}
		for joint_node, j in rig.joint_nodes {
			rig.scratch_mats[j] = vmath.mul_mat_mat(node_world(rig, joint_node), rig.ibms[j])
		}
	}
}

// Rewrites the moving vertex ranges of sub.mesh from the bind arrays at the
// given animation time. No-op without parts or an animation. Weights were
// normalized at load; out-of-range joint indices (impossible after load
// validation) contribute weight 0.
apply_animation :: proc(sub: ^Submesh, time_s: f32, anim_index: int = 0) {
	if len(sub.bind.position) == 0 || len(sub.bind.position) != len(sub.mesh.positions) {
		return
	}

	stale_tangents := false
	for &part in sub.parts {
		rig := part.rig
		if !rig.has_anim || anim_index < 0 || anim_index >= len(rig.anims) {
			continue
		}

		anim := &rig.anims[anim_index]
		if len(anim.channels) == 0 {
			continue
		}

		t := time_s
		if anim.duration > 0 {
			t = time_s - math.floor(time_s / anim.duration) * anim.duration
			if t < 0 {
				t += anim.duration
			}
		}

		evaluate_pose(rig, anim_index, t)
		pose_part(sub, &part, anim, t)
		stale_tangents ||= .Tangent not_in part.authored
	}
	if stale_tangents &&
	   uses_tangents(sub) &&
	   len(sub.mesh.tangents) == len(sub.mesh.positions) &&
	   len(sub.mesh.positions) > 0 {
		mesh.compute_tangent_frames(&sub.mesh)
	}
}

// Whether any material `sub` can be drawn with reads tangents: for a normal map
// or an anisotropic highlight.
@(private = "file")
uses_tangents :: proc(sub: ^Submesh) -> bool {
	reads :: proc(material: ^materials.Loaded) -> bool {
		return .Normal in material.present || material.factors.anisotropy != 0
	}
	if reads(&sub.material) {
		return true
	}
	for &variant in sub.variants {
		if reads(&variant.material) {
			return true
		}
	}
	return false
}

// `base` plus its weighted deltas, one block of `stride` vertices per target.
@(private = "file")
morphed :: #force_inline proc(base: $T, deltas: []T, weights: []f32, block, stride: int) -> T {
	value := base
	for w, ti in weights {
		if w == 0 {
			continue
		}
		value += deltas[block + ti * stride] * w
	}
	return value
}

@(private = "file")
pose_part :: proc(sub: ^Submesh, part: ^Anim_Part, anim: ^Animation, t: f32) {
	rig := part.rig
	weights := part.morph_weights_static
	if part.morph_count > 0 && len(rig.scratch_weights) >= part.morph_count {
		copy(rig.scratch_weights[:part.morph_count], part.morph_weights_static)
		for channel in anim.channels {
			if channel.path == .Weights && channel.node == part.morph_node {
				sampler := &anim.samplers[channel.sampler]
				if sampler.weights_components == part.morph_count {
					sample_all(
						sampler,
						t,
						rig.scratch_weights[:part.morph_count],
						sampler.weights_components,
					)
				}
			}
		}
		weights = rig.scratch_weights[:part.morph_count]
	}

	// A rig without joints moves its node's vertices as the load bake placed them.
	skinned := len(rig.joint_nodes) > 0
	world: vmath.Mat4
	normal_rows: [3]vmath.Vec3
	determinant: f32
	if !skinned {
		world = node_world(rig, part.node)
		normal_rows, determinant = normal_matrix(world)
		mirrored := determinant < 0 && sub.mesh.topology == .Triangles
		if mirrored != part.mirrored {
			turn_round(sub.mesh.indices[part.first_index:][:part.index_count])
			part.mirrored = mirrored
		}
	}
	for local in 0 ..< part.vertex_count {
		vertex := part.first_vertex + local
		blended: vmath.Mat4
		if !skinned {
			blended = world
		} else {
			for c in 0 ..< 4 {
				w := sub.skin.weight[vertex][c]
				if w == 0 {
					continue
				}

				joint := sub.skin.joint[vertex][c]
				if int(joint) >= len(rig.scratch_mats) {
					continue
				}

				m := rig.scratch_mats[joint]
				for col in 0 ..< 4 {
					for row in 0 ..< 4 {
						blended[col][row] += m[col][row] * w
					}
				}
			}
		}

		bp := sub.bind.position[vertex]
		bn := sub.bind.normal[vertex] if vertex < len(sub.bind.normal) else vmath.Vec3{}
		bt :=
			sub.bind.tangent[vertex] if vertex < len(sub.bind.tangent) else vmath.Vec4{1, 0, 0, 1}
		// Morph deltas come in one block of the part's vertices per target.
		block := part.morph_start + local
		for ti in 0 ..< part.morph_count {
			w := weights[ti]
			if w == 0 {
				continue
			}

			delta := block + ti * part.vertex_count
			d := sub.morph.position[delta]
			bp = {bp.x + w * d.x, bp.y + w * d.y, bp.z + w * d.z}
			if .Normal in part.morphed {
				nd := sub.morph.normal[delta]
				bn = {bn.x + w * nd.x, bn.y + w * nd.y, bn.z + w * nd.z}
			}
			if .Tangent in part.morphed {
				td := sub.morph.tangent[delta]
				bt = {bt.x + w * td.x, bt.y + w * td.y, bt.z + w * td.z, bt.w}
			}
		}

		p := vmath.mul_mat_vec(blended, {bp.x, bp.y, bp.z, 1})
		sub.mesh.positions[vertex] = {p.x, p.y, p.z}
		if .Normal in part.authored && vertex < len(sub.mesh.normals) {
			n: vmath.Vec3
			if skinned {
				v := vmath.mul_mat_vec(blended, {bn.x, bn.y, bn.z, 0})
				n = {v.x, v.y, v.z}
			} else {
				n = {
					vmath.dot(normal_rows[0], bn),
					vmath.dot(normal_rows[1], bn),
					vmath.dot(normal_rows[2], bn),
				}
			}
			sub.mesh.normals[vertex] = vmath.normalize(n)
		}
		if .Tangent in part.authored && vertex < len(sub.mesh.tangents) {
			tv := vmath.mul_mat_vec(blended, {bt.x, bt.y, bt.z, 0})
			nt := vmath.normalize(vmath.Vec3{tv.x, tv.y, tv.z})
			handedness := -bt.w if !skinned && determinant < 0 else bt.w
			sub.mesh.tangents[vertex] = {nt.x, nt.y, nt.z, handedness}
		}
		if part.morph_count > 0 {
			active := weights[:part.morph_count]
			stride := part.vertex_count
			if .Uv0 in part.morphed && vertex < len(sub.mesh.uvs) && vertex < len(sub.bind.uv0) {
				uv := sub.bind.uv0[vertex]
				sub.mesh.uvs[vertex] = morphed(uv, sub.morph.uv0[:], active, block, stride)
			}
			if .Uv1 in part.morphed &&
			   vertex < len(sub.mesh.uv1s) &&
			   vertex < len(sub.bind.uv1) {
				uv := sub.bind.uv1[vertex]
				sub.mesh.uv1s[vertex] = morphed(uv, sub.morph.uv1[:], active, block, stride)
			}
			if .Color in part.morphed &&
			   vertex < len(sub.mesh.colors) &&
			   vertex < len(sub.bind.color) {
				color := sub.bind.color[vertex]
				sub.mesh.colors[vertex] = morphed(
					color,
					sub.morph.color[:],
					active,
					block,
					stride,
				)
			}
		}
	}
	// Moved geometry without authored normals keeps them from its faces.
	if !skinned && .Normal not_in part.authored && sub.mesh.topology == .Triangles {
		mesh.recompute_normals(
			&sub.mesh,
			sub.mesh.indices[part.first_index:part.first_index + part.index_count],
			part.first_vertex,
			part.vertex_count,
		)
	}
}
