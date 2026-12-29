package gltf

// Temporary load fingerprint for the refactor: hashes every loaded stream so
// loader changes can be proved value-identical. Deleted when the refactor ends.

import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import materials "src:material"
import "src:pbr"
import "src:texture"
import "src:vmath"

@(private = "file")
fp_mix :: proc(h: ^xxhash.XXH64_hash, data: []u8) {
	if len(data) == 0 {
		h^ = xxhash.XXH3_64_with_seed({0}, u64(h^))
		return
	}
	h^ = xxhash.XXH3_64_with_seed(data, u64(h^))
}

@(private = "file")
fp_int :: proc(h: ^xxhash.XXH64_hash, v: int) {
	b := transmute([8]u8)i64(v)
	fp_mix(h, b[:])
}

@(private = "file")
fp_bool :: proc(h: ^xxhash.XXH64_hash, v: bool) {
	fp_int(h, 1 if v else 0)
}

@(private = "file")
fp_f32 :: proc(h: ^xxhash.XXH64_hash, v: f32) {
	b := transmute([4]u8)transmute(u32)v
	fp_mix(h, b[:])
}

@(private = "file")
fp_v2 :: proc(h: ^xxhash.XXH64_hash, v: vmath.Vec2) {
	fp_f32(h, v.x)
	fp_f32(h, v.y)
}

@(private = "file")
fp_v3 :: proc(h: ^xxhash.XXH64_hash, v: vmath.Vec3) {
	fp_f32(h, v.x)
	fp_f32(h, v.y)
	fp_f32(h, v.z)
}

@(private = "file")
fp_v4 :: proc(h: ^xxhash.XXH64_hash, v: vmath.Vec4) {
	fp_f32(h, v.x)
	fp_f32(h, v.y)
	fp_f32(h, v.z)
	fp_f32(h, v.w)
}

@(private = "file")
fp_uvt :: proc(h: ^xxhash.XXH64_hash, t: pbr.Uv_Transform) {
	fp_v2(h, t.offset)
	fp_f32(h, t.rotation)
	fp_v2(h, t.scale)
}

@(private = "file")
fp_texture :: proc(h: ^xxhash.XXH64_hash, present: bool, tex: ^texture.Texture) {
	fp_bool(h, present)
	if !present {
		return
	}
	fp_int(h, int(tex.color_space))
	fp_int(h, int(tex.wrap_s))
	fp_int(h, int(tex.wrap_t))
	fp_int(h, int(tex.mag_filter))
	fp_int(h, int(tex.min_filter))
	fp_f32(h, tex.anisotropy)
	fp_int(h, len(tex.levels))
	for &level in tex.levels {
		fp_int(h, level.width)
		fp_int(h, level.height)
		fp_int(h, int(level.layout))
		fp_int(h, int(level.stride))
		fp_int(h, int(level.fill))
		fp_mix(h, slice.to_bytes(level.texels))
	}
}

@(private = "file")
fp_material :: proc(h: ^xxhash.XXH64_hash, m: ^materials.Loaded) {
	f := &m.factors
	fp_v3(h, f.base_color)
	fp_f32(h, f.metallic)
	fp_f32(h, f.perceptual_roughness)
	fp_f32(h, f.env_specular_scale)
	fp_f32(h, f.clearcoat)
	fp_f32(h, f.clearcoat_roughness)
	fp_f32(h, f.specular_factor)
	fp_int(h, f.specular_texcoord)
	fp_v3(h, f.specular_color_factor)
	fp_int(h, f.specular_color_texcoord)
	fp_uvt(h, f.specular_transform)
	fp_uvt(h, f.specular_color_transform)
	fp_f32(h, f.retroreflection)
	fp_int(h, f.retroreflection_texcoord)
	fp_uvt(h, f.retroreflection_transform)
	fp_bool(h, f.unlit)
	fp_f32(h, f.ior)
	fp_v3(h, f.sheen_color_factor)
	fp_int(h, f.sheen_color_texcoord)
	fp_f32(h, f.sheen_roughness_factor)
	fp_int(h, f.sheen_roughness_texcoord)
	fp_uvt(h, f.sheen_color_transform)
	fp_uvt(h, f.sheen_roughness_transform)
	fp_f32(h, f.anisotropy)
	fp_f32(h, f.anisotropy_rotation)
	fp_int(h, f.anisotropy_texcoord)
	fp_uvt(h, f.anisotropy_transform)
	fp_v2(h, f.anisotropy_direction)
	fp_f32(h, f.iridescence)
	fp_f32(h, f.iridescence_ior)
	fp_f32(h, f.iridescence_thickness_minimum)
	fp_f32(h, f.iridescence_thickness_maximum)
	fp_f32(h, f.iridescence_thickness)
	fp_int(h, f.iridescence_texcoord)
	fp_uvt(h, f.iridescence_transform)
	fp_int(h, f.iridescence_thickness_texcoord)
	fp_uvt(h, f.iridescence_thickness_transform)
	fp_f32(h, f.transmission)
	fp_f32(h, f.thickness)
	fp_int(h, f.thickness_texcoord)
	fp_uvt(h, f.thickness_transform)
	fp_v3(h, f.attenuation_color)
	fp_f32(h, f.attenuation_distance)
	fp_int(h, f.transmission_texcoord)
	fp_uvt(h, f.transmission_transform)
	fp_v3(h, f.emissive)
	fp_f32(h, f.occlusion_strength)
	fp_bool(h, f.double_sided)
	fp_f32(h, f.alpha)
	fp_f32(h, f.alpha_cutoff)
	fp_int(h, int(f.alpha_mode))
	fp_int(h, f.base_texcoord)
	fp_int(h, f.mr_texcoord)
	fp_int(h, f.normal_texcoord)
	fp_int(h, f.occlusion_texcoord)
	fp_int(h, f.emissive_texcoord)
	fp_int(h, f.clearcoat_texcoord)
	fp_int(h, f.coat_rough_texcoord)
	fp_uvt(h, f.base_transform)
	fp_uvt(h, f.mr_transform)
	fp_uvt(h, f.normal_transform)
	fp_uvt(h, f.occlusion_transform)
	fp_uvt(h, f.emissive_transform)
	fp_uvt(h, f.clearcoat_transform)
	fp_uvt(h, f.coat_rough_transform)

	fp_texture(h, m.has_base_color_texture, &m.base_color_texture)
	fp_texture(h, m.has_metallic_roughness_texture, &m.metallic_roughness_texture)
	fp_texture(h, m.has_normal_map_texture, &m.normal_map_texture)
	fp_texture(h, m.has_emissive_texture, &m.emissive_texture)
	fp_texture(h, m.has_occlusion_texture, &m.occlusion_texture)
	fp_texture(h, m.has_clearcoat_texture, &m.clearcoat_texture)
	fp_texture(h, m.has_clearcoat_roughness_texture, &m.clearcoat_roughness_texture)
	fp_texture(h, m.has_specular_texture, &m.specular_texture)
	fp_texture(h, m.has_specular_color_texture, &m.specular_color_texture)
	fp_texture(h, m.has_retroreflection_texture, &m.retroreflection_texture)
	fp_texture(h, m.has_sheen_color_texture, &m.sheen_color_texture)
	fp_texture(h, m.has_sheen_roughness_texture, &m.sheen_roughness_texture)
	fp_texture(h, m.has_anisotropy_texture, &m.anisotropy_texture)
	fp_texture(h, m.has_transmission_texture, &m.transmission_texture)
	fp_texture(h, m.has_iridescence_texture, &m.iridescence_texture)
	fp_texture(h, m.has_iridescence_thickness_texture, &m.iridescence_thickness_texture)
	fp_texture(h, m.has_thickness_texture, &m.thickness_texture)
}

@(private = "file")
fp_collect :: proc(dir: string, paths: ^[dynamic]string) {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		return
	}
	for info in infos {
		path := strings.concatenate({dir, "/", info.name}, context.temp_allocator)
		if info.type == .Directory {
			fp_collect(path, paths)
		} else if strings.has_suffix(info.name, ".glb") || strings.has_suffix(info.name, ".gltf") {
			append(paths, path)
		}
	}
}

@(test)
test_load_fingerprint :: proc(t: ^testing.T) {
	paths: [dynamic]string
	defer delete(paths)
	fp_collect("assets/models", &paths)
	slice.sort(paths[:])
	// CI checks out only the committed models; the fingerprint needs the
	// downloaded catalogue, so it says nothing there.
	if len(paths) <= 20 {
		fmt.printfln("FP SKIP %d models", len(paths))
		return
	}

	total: xxhash.XXH64_hash
	for path in paths {
		cam: Authored_Camera
		lights: [dynamic]Light
		submeshes, err := load(path, context.allocator, &cam, &lights)
		if err != .None {
			fmt.printfln("FP %s FAIL %v", path, err)
			seed: xxhash.XXH64_hash = total ~ xxhash.XXH64_hash(int(err))
			total = xxhash.XXH3_64_with_seed(transmute([]u8)path, seed)
			continue
		}
		defer destroy(&submeshes)

		h: xxhash.XXH64_hash
		fp_v3(&h, cam.position)
		fp_v3(&h, cam.forward)
		fp_f32(&h, cam.fov_y)
		fp_f32(&h, cam.near)
		fp_f32(&h, cam.far)
		fp_int(&h, len(lights))
		for light in lights {
			fp_int(&h, int(light.kind))
			fp_v3(&h, light.color)
			fp_f32(&h, light.intensity)
			fp_f32(&h, light.range)
			fp_v3(&h, light.position)
			fp_v3(&h, light.direction)
			fp_f32(&h, light.inner_cone)
			fp_f32(&h, light.outer_cone)
			fp_f32(&h, light.size)
			fp_bool(&h, light.reflected)
		}
		delete(lights)

		fp_int(&h, len(submeshes))
		for &sub in submeshes {
			fp_mix(&h, slice.to_bytes(sub.mesh.positions[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.normals[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.uvs[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.uv1s[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.tangents[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.colors[:]))
			fp_mix(&h, slice.to_bytes(sub.mesh.indices[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_positions[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_normals[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_tangents[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_joints[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_weights[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_positions[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_normals[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_tangents[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_uvs[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_uv1s[:]))
			fp_mix(&h, slice.to_bytes(sub.bind_colors[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_uvs[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_uv1s[:]))
			fp_mix(&h, slice.to_bytes(sub.morph_colors[:]))
			fp_material(&h, &sub.material)
			for &variant, vi in sub.variant_materials {
				fp_bool(&h, sub.variant_present[vi])
				fp_material(&h, &variant)
			}
		}
		for time_s in ([]f32{0, 0.37, 1.9}) {
			for &sub in submeshes {
				apply_animation(&sub, time_s)
			}
			for &sub in submeshes {
				fp_mix(&h, slice.to_bytes(sub.mesh.positions[:]))
				fp_mix(&h, slice.to_bytes(sub.mesh.normals[:]))
				fp_mix(&h, slice.to_bytes(sub.mesh.tangents[:]))
			}
		}
		fmt.printfln("FP %s %016x", path, u64(h))
		seed: xxhash.XXH64_hash = total ~ h
		total = xxhash.XXH3_64_with_seed(transmute([]u8)path, seed)
	}
	fmt.printfln("FP TOTAL %016x", u64(total))
}
