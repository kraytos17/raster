package assets

import "core:math"
import "src:vmath"

// Animation playback over the static skinning bake: bind-pose arrays and
// skin indices/weights live on each Gltf_Submesh; the shared Skin_Rig holds
// the node hierarchy, rest TRS, inverse bind matrices, and the first
// animation. gltf_apply_animation re-skins bind -> mesh in place per frame.

Gltf_Anim_Path :: enum {
	Translation,
	Rotation,
	Scale,
	Weights,
}

Gltf_Anim_Interpolation :: enum {
	Linear,
	Step,
	CubicSpline,
}

Gltf_Sampler :: struct {
	times:         []f32,
	output:        []f32,
	components:    int,
	interpolation: Gltf_Anim_Interpolation,
}

Gltf_Channel :: struct {
	sampler: int,
	node:    int,
	path:    Gltf_Anim_Path,
}

Gltf_Animation :: struct {
	samplers: []Gltf_Sampler,
	channels: []Gltf_Channel,
	duration: f32,
}

Skin_Rig :: struct {
	parents:         []int,
	rest_t:          []vmath.Vec3f,
	rest_r:          []vmath.Vec4f,
	rest_s:          []vmath.Vec3f,
	rest_local:      []vmath.Mat4f,
	joint_nodes:     []int,
	ibms:            []vmath.Mat4f,
	anims:           []Gltf_Animation,
	has_anim:        bool,
	owns_shared:     bool, // parents/rest/anim shared with other rigs; only rig 0 owns
	scratch_t:       []vmath.Vec3f,
	scratch_r:       []vmath.Vec4f,
	scratch_s:       []vmath.Vec3f,
	scratch_locals:  []vmath.Mat4f,
	scratch_mats:    []vmath.Mat4f,
	scratch_path:    []int,
	scratch_weights: []f32,
	cached_time:     f32,
	cached_anim:     int,
	cache_valid:     bool,
	eval_count:      int, // pose evaluations performed (diagnostics/tests)
}

gltf_skin_rig_destroy :: proc(rig: ^Skin_Rig) {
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
	if rig.owns_shared {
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
	}
	free(rig)
}

@(private = "file")
gltf_slerp :: proc(a, b: vmath.Vec4f, t: f32) -> vmath.Vec4f {
	dot := a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
	end := b
	if dot < 0 {
		dot = -dot
		end = {-end.x, -end.y, -end.z, -end.w}
	}
	if dot > 0.9995 {
		lerped := vmath.Vec4f {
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
@(private = "file")
gltf_sampler_segment :: proc(sampler: ^Gltf_Sampler, time_s: f32) -> (int, f32) {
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
@(private = "file")
gltf_sample_cubic :: proc(sampler: ^Gltf_Sampler, time_s: f32) -> vmath.Vec4f {
	comps := sampler.components
	stride := comps * 3
	values := [4]f32{1, 1, 1, 1}
	index, u := gltf_sampler_segment(sampler, time_s)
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
@(private = "file")
gltf_sample_all :: proc(sampler: ^Gltf_Sampler, time_s: f32, out: []f32) {
	comps := min(len(out), sampler.components)
	if sampler.interpolation == .CubicSpline {
		stride := sampler.components * 3
		index, u := gltf_sampler_segment(sampler, time_s)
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

	index, alpha := gltf_sampler_segment(sampler, time_s)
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
gltf_sample_vec :: proc(sampler: ^Gltf_Sampler, time_s: f32) -> vmath.Vec4f {
	if sampler.interpolation == .CubicSpline {
		return gltf_sample_cubic(sampler, time_s)
	}

	index, alpha := gltf_sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	factor := alpha
	if sampler.interpolation == .Step {
		factor = 0
	}

	out: vmath.Vec4f
	values := [4]f32{1, 1, 1, 1}
	for c in 0 ..< comps {
		values[c] = sampler.output[base + c] * (1 - factor) + sampler.output[next + c] * factor
	}

	out = {values[0], values[1], values[2], values[3]}
	return out
}

@(private = "file")
gltf_sample_rotation :: proc(sampler: ^Gltf_Sampler, time_s: f32) -> vmath.Vec4f {
	if sampler.interpolation == .CubicSpline {
		raw := gltf_sample_cubic(sampler, time_s)
		len_sq := raw.x * raw.x + raw.y * raw.y + raw.z * raw.z + raw.w * raw.w
		if len_sq <= 0 {
			return {0, 0, 0, 1}
		}

		inv_len := 1 / math.sqrt(len_sq)
		return {raw.x * inv_len, raw.y * inv_len, raw.z * inv_len, raw.w * inv_len}
	}

	index, alpha := gltf_sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	a := vmath.Vec4f {
		sampler.output[base],
		sampler.output[base + 1],
		sampler.output[base + 2],
		sampler.output[base + 3],
	}
	if sampler.interpolation == .Step || alpha == 0 {
		return a
	}
	b := vmath.Vec4f {
		sampler.output[next],
		sampler.output[next + 1],
		sampler.output[next + 2],
		sampler.output[next + 3],
	}
	return gltf_slerp(a, b, alpha)
}

// Re-skins sub.mesh from its bind arrays at the given animation time.
// No-op for submeshes without a rig/animation. Weights were normalized at
// load; out-of-range joint indices (impossible after load validation)
// contribute weight 0.
gltf_apply_animation :: proc(sub: ^Gltf_Submesh, time_s: f32, anim_index: int = 0) {
	rig := sub.skin_rig
	if rig == nil ||
	   !rig.has_anim ||
	   len(sub.bind_positions) == 0 ||
	   len(sub.bind_positions) != len(sub.mesh.positions) {
		return
	}
	if anim_index < 0 || anim_index >= len(rig.anims) {
		return
	}

	anim := &rig.anims[anim_index]
	if len(anim.channels) == 0 {
		return
	}

	t := time_s
	if anim.duration > 0 {
		t = time_s - math.floor(time_s / anim.duration) * anim.duration
		if t < 0 {
			t += anim.duration
		}
	}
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
				v := gltf_sample_vec(sampler, t)
				rig.scratch_t[channel.node] = {v.x, v.y, v.z}
			case .Rotation:
				rig.scratch_r[channel.node] = gltf_sample_rotation(sampler, t)
			case .Scale:
				v := gltf_sample_vec(sampler, t)
				rig.scratch_s[channel.node] = {v.x, v.y, v.z}
			case .Weights:
				continue
			}
			// Recompute after every TRS channel so the last override for a
			// node wins; unanimated nodes keep their exact rest local
			// matrix (including matrix-style nodes above the skeleton).
			// Weights channels never touch locals (their node may be a
			// matrix node, whose local must stay the rest matrix).
			rig.scratch_locals[channel.node] = gltf_trs_matrix(
				rig.scratch_t[channel.node],
				rig.scratch_r[channel.node],
				rig.scratch_s[channel.node],
			)
		}
		for joint_node, j in rig.joint_nodes {
			depth := 0
			node := joint_node
			for node >= 0 && depth < len(rig.scratch_path) && depth < 128 {
				rig.scratch_path[depth] = node
				depth += 1
				node = rig.parents[node]
			}

			world := vmath.identity4f()
			for k := depth - 1; k >= 0; k -= 1 {
				n := rig.scratch_path[k]
				world = vmath.mul_mat_mat(world, rig.scratch_locals[n])
			}
			rig.scratch_mats[j] = vmath.mul_mat_mat(world, rig.ibms[j])
		}
	}

	vertex_count := len(sub.bind_positions)
	weights := sub.morph_weights_static
	if sub.morph_count > 0 && len(rig.scratch_weights) >= sub.morph_count {
		copy(rig.scratch_weights[:sub.morph_count], sub.morph_weights_static)
		for channel in anim.channels {
			if channel.path == .Weights && channel.node == sub.morph_node {
				sampler := &anim.samplers[channel.sampler]
				if sampler.components == sub.morph_count {
					gltf_sample_all(sampler, t, rig.scratch_weights[:sub.morph_count])
				}
			}
		}
		weights = rig.scratch_weights[:sub.morph_count]
	}
	for vertex in 0 ..< vertex_count {
		blended: vmath.Mat4f
		if len(rig.joint_nodes) == 0 {
			blended = vmath.identity4f()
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
		bn := sub.bind_normals[vertex] if vertex < len(sub.bind_normals) else vmath.Vec3f{}
		bt :=
			sub.bind_tangents[vertex] if vertex < len(sub.bind_tangents) else vmath.Vec4f{1, 0, 0, 1}
		if sub.morph_count > 0 {
			for ti in 0 ..< sub.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_positions[ti * vertex_count + vertex]
				bp = {bp.x + w * d.x, bp.y + w * d.y, bp.z + w * d.z}
				if sub.morph_normals_valid {
					nd := sub.morph_normals[ti * vertex_count + vertex]
					bn = {bn.x + w * nd.x, bn.y + w * nd.y, bn.z + w * nd.z}
				}
				if sub.morph_tangents_valid {
					td := sub.morph_tangents[ti * vertex_count + vertex]
					bt = {bt.x + w * td.x, bt.y + w * td.y, bt.z + w * td.z, bt.w}
				}
			}
		}

		p := vmath.mul_mat_vec(blended, {bp.x, bp.y, bp.z, 1})
		sub.mesh.positions[vertex] = {p.x, p.y, p.z}
		if sub.bind_normals_valid && vertex < len(sub.mesh.normals) {
			n := vmath.mul_mat_vec(blended, {bn.x, bn.y, bn.z, 0})
			sub.mesh.normals[vertex] = vmath.normalize(vmath.Vec3f{n.x, n.y, n.z})
		}
		if sub.bind_tangents_valid && vertex < len(sub.mesh.tangents) {
			tv := vmath.mul_mat_vec(blended, {bt.x, bt.y, bt.z, 0})
			nt := vmath.normalize(vmath.Vec3f{tv.x, tv.y, tv.z})
			sub.mesh.tangents[vertex] = {nt.x, nt.y, nt.z, bt.w}
		}
		if sub.morph_count > 0 &&
		   sub.morph_uvs_valid &&
		   vertex < len(sub.mesh.uvs) &&
		   vertex < len(sub.bind_uvs) {
			uv := sub.bind_uvs[vertex]
			for ti in 0 ..< sub.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}
				d := sub.morph_uvs[ti * vertex_count + vertex]
				uv = {uv.x + w * d.x, uv.y + w * d.y}
			}
			sub.mesh.uvs[vertex] = uv
		}
		if sub.morph_count > 0 &&
		   sub.morph_uv1s_valid &&
		   vertex < len(sub.mesh.uv1s) &&
		   vertex < len(sub.bind_uv1s) {
			uv := sub.bind_uv1s[vertex]
			for ti in 0 ..< sub.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_uv1s[ti * vertex_count + vertex]
				uv = {uv.x + w * d.x, uv.y + w * d.y}
			}
			sub.mesh.uv1s[vertex] = uv
		}
		if sub.morph_count > 0 &&
		   sub.morph_colors_valid &&
		   vertex < len(sub.mesh.colors) &&
		   vertex < len(sub.bind_colors) {
			col := sub.bind_colors[vertex]
			for ti in 0 ..< sub.morph_count {
				w := weights[ti]
				if w == 0 {
					continue
				}

				d := sub.morph_colors[ti * vertex_count + vertex]
				col = {col.x + w * d.x, col.y + w * d.y, col.z + w * d.z, col.w + w * d.w}
			}
			sub.mesh.colors[vertex] = col
		}
	}
	if !sub.bind_tangents_valid &&
	   len(sub.mesh.tangents) == len(sub.mesh.positions) &&
	   len(sub.mesh.positions) > 0 {
		compute_tangent_frames(&sub.mesh)
	}
}
