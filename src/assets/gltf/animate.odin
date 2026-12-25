package gltf

import "core:math"
import "src:assets"
import "src:vmath"

// Animation playback over the static bake: bind-pose arrays and skin
// indices/weights live on each Submesh, whose parts list the vertex ranges
// that move. A Skin_Rig poses one skin, or with no joints whole nodes; all
// rigs of a document share the hierarchy and animations. apply_animation
// rewrites bind -> mesh in place per frame.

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

Sampler :: struct {
	times:         []f32,
	output:        []f32,
	components:    int,
	interpolation: Anim_Interpolation,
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

@(private)
slerp :: proc(a, b: vmath.Vec4, t: f32) -> vmath.Vec4 {
	dot := a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
	end := b
	if dot < 0 {
		dot = -dot
		end = {-end.x, -end.y, -end.z, -end.w}
	}
	if dot > 0.9995 {
		lerped := vmath.Vec4 {
			a.x + (end.x - a.x) * t,
			a.y + (end.y - a.y) * t,
			a.z + (end.z - a.z) * t,
			a.w + (end.w - a.w) * t,
		}

		len_sq :=
			lerped.x * lerped.x + lerped.y * lerped.y + lerped.z * lerped.z + lerped.w * lerped.w
		if len_sq <= 0 {
			return a
		}

		inv_len := 1 / math.sqrt(len_sq)
		return {lerped.x * inv_len, lerped.y * inv_len, lerped.z * inv_len, lerped.w * inv_len}
	}

	theta := math.acos(clamp(dot, -1, 1))
	sin_theta := math.sin(theta)
	wa := math.sin((1 - t) * theta) / sin_theta
	wb := math.sin(t * theta) / sin_theta
	return {
		a.x * wa + end.x * wb,
		a.y * wa + end.y * wb,
		a.z * wa + end.z * wb,
		a.w * wa + end.w * wb,
	}
}

// Finds the segment containing time_s; returns (index, alpha) with the
// sample taken between keys index and index+1 (alpha 0 at/before the first
// key, 1 past the last).
@(private)
sampler_segment :: proc(sampler: ^Sampler, time_s: f32) -> (int, f32) {
	if len(sampler.times) <= 1 || time_s <= sampler.times[0] {
		return 0, 0
	}

	last := len(sampler.times) - 1
	if time_s >= sampler.times[last] {
		return last, 0
	}
	for i in 0 ..< last {
		if time_s < sampler.times[i + 1] {
			span := sampler.times[i + 1] - sampler.times[i]
			alpha := (time_s - sampler.times[i]) / span if span > 0 else 0
			return i, alpha
		}
	}
	return last, 0
}

// Cubic Hermite over [inTangent, value, outTangent] triplets per key.
// Returns components in x..w by index; untouched components are 1.
@(private)
sample_cubic :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	comps := sampler.components
	stride := comps * 3
	values := [4]f32{1, 1, 1, 1}
	index, u := sampler_segment(sampler, time_s)
	last := len(sampler.times) - 1
	if index >= last {
		for c in 0 ..< comps {
			values[c] = sampler.output[last * stride + comps + c]
		}
		return {values[0], values[1], values[2], values[3]}
	}

	dt := sampler.times[index + 1] - sampler.times[index]
	if dt == 0 {
		for c in 0 ..< comps {
			values[c] = sampler.output[index * stride + comps + c]
		}
		return {values[0], values[1], values[2], values[3]}
	}

	u2 := u * u
	u3 := u2 * u
	h00 := 2 * u3 - 3 * u2 + 1
	h10 := u3 - 2 * u2 + u
	h01 := -2 * u3 + 3 * u2
	h11 := u3 - u2
	for c in 0 ..< comps {
		v0 := sampler.output[index * stride + comps + c]
		m0 := sampler.output[index * stride + 2 * comps + c]
		v1 := sampler.output[(index + 1) * stride + comps + c]
		m1 := sampler.output[(index + 1) * stride + c]
		values[c] = h00 * v0 + dt * h10 * m0 + h01 * v1 + dt * h11 * m1
	}
	return {values[0], values[1], values[2], values[3]}
}

// Generic per-component sampling into out (morph weights: arbitrary
// component counts). Linear/Step/CUBICSPLINE per component.
@(private)
sample_all :: proc(sampler: ^Sampler, time_s: f32, out: []f32) {
	comps := min(len(out), sampler.components)
	if sampler.interpolation == .CubicSpline {
		stride := sampler.components * 3
		index, u := sampler_segment(sampler, time_s)
		last := len(sampler.times) - 1
		if index >= last {
			for c in 0 ..< comps {
				out[c] = sampler.output[last * stride + sampler.components + c]
			}
			return
		}

		dt := sampler.times[index + 1] - sampler.times[index]
		if dt == 0 {
			for c in 0 ..< comps {
				out[c] = sampler.output[index * stride + sampler.components + c]
			}
			return
		}

		u2 := u * u
		u3 := u2 * u
		h00 := 2 * u3 - 3 * u2 + 1
		h10 := u3 - 2 * u2 + u
		h01 := -2 * u3 + 3 * u2
		h11 := u3 - u2
		for c in 0 ..< comps {
			v0 := sampler.output[index * stride + sampler.components + c]
			m0 := sampler.output[index * stride + 2 * sampler.components + c]
			v1 := sampler.output[(index + 1) * stride + sampler.components + c]
			m1 := sampler.output[(index + 1) * stride + c]
			out[c] = h00 * v0 + dt * h10 * m0 + h01 * v1 + dt * h11 * m1
		}
		return
	}

	index, alpha := sampler_segment(sampler, time_s)
	base := index * sampler.components
	next := min(index + 1, len(sampler.times) - 1) * sampler.components
	factor := alpha
	if sampler.interpolation == .Step {
		factor = 0
	}
	for c in 0 ..< comps {
		out[c] = sampler.output[base + c] * (1 - factor) + sampler.output[next + c] * factor
	}
}

@(private = "file")
sample_vec :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	if sampler.interpolation == .CubicSpline {
		return sample_cubic(sampler, time_s)
	}

	index, alpha := sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	factor := alpha
	if sampler.interpolation == .Step {
		factor = 0
	}

	out: vmath.Vec4
	values := [4]f32{1, 1, 1, 1}
	for c in 0 ..< comps {
		values[c] = sampler.output[base + c] * (1 - factor) + sampler.output[next + c] * factor
	}

	out = {values[0], values[1], values[2], values[3]}
	return out
}

@(private = "file")
sample_rotation :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	if sampler.interpolation == .CubicSpline {
		raw := sample_cubic(sampler, time_s)
		len_sq := raw.x * raw.x + raw.y * raw.y + raw.z * raw.z + raw.w * raw.w
		if len_sq <= 0 {
			return {0, 0, 0, 1}
		}

		inv_len := 1 / math.sqrt(len_sq)
		return {raw.x * inv_len, raw.y * inv_len, raw.z * inv_len, raw.w * inv_len}
	}

	index, alpha := sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	a := vmath.Vec4 {
		sampler.output[base],
		sampler.output[base + 1],
		sampler.output[base + 2],
		sampler.output[base + 3],
	}
	if sampler.interpolation == .Step || alpha == 0 {
		return a
	}
	b := vmath.Vec4 {
		sampler.output[next],
		sampler.output[next + 1],
		sampler.output[next + 2],
		sampler.output[next + 3],
	}
	return slerp(a, b, alpha)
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

	world := vmath.identity()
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
	if len(sub.bind_positions) == 0 || len(sub.bind_positions) != len(sub.mesh.positions) {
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
		stale_tangents ||= !part.tangents_valid
	}

	if stale_tangents &&
	   len(sub.mesh.tangents) == len(sub.mesh.positions) &&
	   len(sub.mesh.positions) > 0 {
		assets.compute_tangent_frames(&sub.mesh)
	}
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
				if sampler.components == part.morph_count {
					sample_all(sampler, t, rig.scratch_weights[:part.morph_count])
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
	}

	for local in 0 ..< part.vertex_count {
		vertex := part.first_vertex + local
		blended: vmath.Mat4
		if !skinned {
			blended = world
		} else {
			for c in 0 ..< 4 {
				w := sub.bind_weights[vertex * 4 + c]
				if w == 0 {
					continue
				}

				joint := sub.bind_joints[vertex * 4 + c]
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

		bp := sub.bind_positions[vertex]
		bn := sub.bind_normals[vertex] if vertex < len(sub.bind_normals) else vmath.Vec3{}
		bt :=
			sub.bind_tangents[vertex] if vertex < len(sub.bind_tangents) else vmath.Vec4{1, 0, 0, 1}
		// Morph deltas come in one block of the part's vertices per target.
		block := part.morph_start + local
		for ti in 0 ..< part.morph_count {
			w := weights[ti]
			if w == 0 {
				continue
			}

			delta := block + ti * part.vertex_count
			d := sub.morph_positions[delta]
			bp = {bp.x + w * d.x, bp.y + w * d.y, bp.z + w * d.z}
			if part.morph_normals_valid {
				nd := sub.morph_normals[delta]
				bn = {bn.x + w * nd.x, bn.y + w * nd.y, bn.z + w * nd.z}
			}
			if part.morph_tangents_valid {
				td := sub.morph_tangents[delta]
				bt = {bt.x + w * td.x, bt.y + w * td.y, bt.z + w * td.z, bt.w}
			}
		}

		p := vmath.mul_mat_vec(blended, {bp.x, bp.y, bp.z, 1})
		sub.mesh.positions[vertex] = {p.x, p.y, p.z}
		if part.normals_valid && vertex < len(sub.mesh.normals) {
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
		if part.tangents_valid && vertex < len(sub.mesh.tangents) {
			tv := vmath.mul_mat_vec(blended, {bt.x, bt.y, bt.z, 0})
			nt := vmath.normalize(vmath.Vec3{tv.x, tv.y, tv.z})
			handedness := -bt.w if !skinned && determinant < 0 else bt.w
			sub.mesh.tangents[vertex] = {nt.x, nt.y, nt.z, handedness}
		}
		if part.morph_count > 0 &&
		   part.morph_uvs_valid &&
		   vertex < len(sub.mesh.uvs) &&
		   vertex < len(sub.bind_uvs) {
			uv := sub.bind_uvs[vertex]
			for ti in 0 ..< part.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_uvs[block + ti * part.vertex_count]
				uv = {uv.x + w * d.x, uv.y + w * d.y}
			}
			sub.mesh.uvs[vertex] = uv
		}
		if part.morph_count > 0 &&
		   part.morph_uv1s_valid &&
		   vertex < len(sub.mesh.uv1s) &&
		   vertex < len(sub.bind_uv1s) {
			uv := sub.bind_uv1s[vertex]
			for ti in 0 ..< part.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_uv1s[block + ti * part.vertex_count]
				uv = {uv.x + w * d.x, uv.y + w * d.y}
			}
			sub.mesh.uv1s[vertex] = uv
		}
		if part.morph_count > 0 &&
		   part.morph_colors_valid &&
		   vertex < len(sub.mesh.colors) &&
		   vertex < len(sub.bind_colors) {
			col := sub.bind_colors[vertex]
			for ti in 0 ..< part.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_colors[block + ti * part.vertex_count]
				col = {col.x + w * d.x, col.y + w * d.y, col.z + w * d.z, col.w + w * d.w}
			}
			sub.mesh.colors[vertex] = col
		}
	}

	// Moved geometry without authored normals keeps them from its faces.
	if !skinned && !part.normals_valid && sub.mesh.topology == .Triangles {
		recompute_normals(
			&sub.mesh,
			sub.mesh.indices[part.first_index:part.first_index + part.index_count],
			part.first_vertex,
			part.vertex_count,
		)
	}
}
