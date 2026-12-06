#pragma once

// Wide quad shading: one trilinear sample per quad for the textured path
// (scalar gathers, wide blend/mix/pack), scalar fragment loop for
// solid-debug and checker fallbacks.

#include <array>
#include <bit>
#include <cstddef>
#include <cstdint>
#include <ranges>
#include <SDL3/SDL.h>

#include "raster/memory/texture.hpp"
#include "raster/pipeline/rasterizer.hpp"
#include "raster/pipeline/simd_quad.hpp"
#include "raster/render/detail/scene_shader.hpp"

namespace raster::render::detail {
    // Shared quad store: one wide trilinear sample per quad for the
    // textured path (scalar gathers, wide blend/mix/pack), scalar
    // fragment loop for solid-debug and checker fallbacks.
    template <typename ColorView, typename Layout>
    void store_shaded_quad(
        ColorView color,
        FloorShader<Layout>& shader,
        const typename FloorShader<Layout>::Varyings& varying_a,
        std::size_t quad_x,
        std::size_t quad_y,
        const QuadBarycentrics& quad,
        const std::array<Vec2f, 4>& quad_uv,
        const std::array<Vec3f, 4>& quad_normal,
        const std::array<Vec3f, 4>& quad_position,
        const std::array<Vec4f, 4>& quad_light,
        const std::array<Vec4f, 4>& quad_tangent,
        float lod,
        float mr_lod,
        float normal_lod
    ) noexcept {
        static const bool profile =
            SDL_GetEnvironmentVariable(SDL_GetEnvironment(), "RASTER_PROFILE") != nullptr;
        if (profile) {
            profile_covered_lanes.fetch_add(
                static_cast<std::uint64_t>(std::popcount(quad.coverage_mask)),
                std::memory_order_relaxed
            );
            profile_visible_lanes.fetch_add(
                static_cast<std::uint64_t>(std::popcount(quad.visible_mask)),
                std::memory_order_relaxed
            );
        }
        if (!shader.uniforms.solid_color_debug
            && shader.uniforms.texture
            != nullptr
            && shader.uniforms.shading
            == SceneShading::Pbr) {
            std::array<float, 4> u{};
            std::array<float, 4> v{};
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                u[lane] = quad_uv[lane].x;
                v[lane] = quad_uv[lane].y;
            }

            // Common-LOD material maps share one four-lane gather/blend pass
            // each. Specular IBL uses the per-lane-LOD quad sampler because
            // roughness can vary per fragment; that sampler fast-paths back
            // to the uniform path when all four lanes share one LOD.
            std::array<Vec3f, 4> sampled_base{};
            shader.uniforms.texture->sample_trilinear_rgb_quad4(u, v, lod, sampled_base);
            std::array<Vec3f, 4> sampled_mr{};
            if (shader.uniforms.metallic_roughness_texture != nullptr) {
                shader.uniforms.metallic_roughness_texture
                    ->sample_trilinear_rgb_quad4(u, v, mr_lod, sampled_mr);
            }

            std::array<Vec3f, 4> sampled_normal{};
            if (shader.uniforms.normal_map != nullptr) {
                shader.uniforms.normal_map
                    ->sample_trilinear_rgb_quad4(u, v, normal_lod, sampled_normal);
            }

            std::array<Vec3f, 4> surf_normals{};
            std::array<pbr::Material, 4> resolved_quads{};
            std::array<bool, 4> lit_quads{};
            // Wide tangent-space perturb: transpose visible lanes to SoA
            // then perturb all four lanes with identical operation order.
            const bool use_normal_map = shader.uniforms.normal_map != nullptr;
            std::array<float, 4> pox{};
            std::array<float, 4> poy{};
            std::array<float, 4> poz{};
            if (use_normal_map) {
                std::array<float, 4> pnx{};
                std::array<float, 4> pny{};
                std::array<float, 4> pnz{};
                std::array<float, 4> ptx{};
                std::array<float, 4> pty{};
                std::array<float, 4> ptz{};
                std::array<float, 4> ptw{};
                std::array<float, 4> pmx{};
                std::array<float, 4> pmy{};
                std::array<float, 4> pmz{};
                for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                    if ((quad.visible_mask & (1U << lane)) == 0U) {
                        continue;
                    }

                    pnx[lane] = quad_normal[lane].x;
                    pny[lane] = quad_normal[lane].y;
                    pnz[lane] = quad_normal[lane].z;
                    ptx[lane] = quad_tangent[lane].x;
                    pty[lane] = quad_tangent[lane].y;
                    ptz[lane] = quad_tangent[lane].z;
                    ptw[lane] = quad_tangent[lane].w;
                    pmx[lane] = sampled_normal[lane].x * 2.0F - 1.0F;
                    pmy[lane] = sampled_normal[lane].y * 2.0F - 1.0F;
                    pmz[lane] = sampled_normal[lane].z * 2.0F - 1.0F;
                }
                simd::perturb_normals4(
                    pnx,
                    pny,
                    pnz,
                    ptx,
                    pty,
                    ptz,
                    ptw,
                    pmx,
                    pmy,
                    pmz,
                    pox,
                    poy,
                    poz
                );
            }
            for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                if ((quad.visible_mask & (1U << lane)) == 0U) {
                    continue;
                }

                const Vec3f surface_normal = use_normal_map
                    ? Vec3f{.x = pox[lane], .y = poy[lane], .z = poz[lane]}
                    : quad_normal[lane];

                surf_normals[lane] = surface_normal;
                resolved_quads[lane] = pbr::resolve_textured_material(
                    shader.uniforms.material,
                    Vec3f{
                        .x = sampled_base[lane].x,
                        .y = sampled_base[lane].y,
                        .z = sampled_base[lane].z,
                    },
                    Vec3f{
                        .x = sampled_mr[lane].x,
                        .y = sampled_mr[lane].y,
                        .z = sampled_mr[lane].z,
                    },
                    shader.uniforms.metallic_roughness_texture != nullptr
                );
                lit_quads[lane] = shader.shadow_lit(quad_light[lane], surface_normal);
            }

            const auto* environment = shader.uniforms.environment;
            const Vec3f ambient_irradiance{
                .x = shader.uniforms.ambient,
                .y = shader.uniforms.ambient,
                .z = shader.uniforms.ambient,
            };

            std::array<Vec3f, 4> irradiance{
                ambient_irradiance,
                ambient_irradiance,
                ambient_irradiance,
                ambient_irradiance,
            };

            std::array<Vec3f, 4> env_specular{};
            std::array<float, 4> dfg_x{};
            std::array<float, 4> dfg_y{};
            // Clearcoat specular IBL contribution, resolved per lane when a
            // nonzero coat is bound alongside an environment; zero otherwise
            // (including the environment-less path below), in which case the
            // shade sum below is bit-identical to the coat-free path.
            std::array<Vec3f, 4> coat_light{};
            if (environment != nullptr) {
                std::array<float, 4> snx{};
                std::array<float, 4> sny{};
                std::array<float, 4> snz{};
                std::array<float, 4> vdx{};
                std::array<float, 4> vdy{};
                std::array<float, 4> vdz{};
                std::array<float, 4> vdot{};
                std::array<float, 4> rough{};
                for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                    if ((quad.visible_mask & (1U << lane)) == 0U) {
                        continue;
                    }

                    const auto shading_normal = raster::normalize(surf_normals[lane]);
                    const auto view_direction = raster::normalize(
                        Vec3f{
                            .x = shader.uniforms.eye_position.x - quad_position[lane].x,
                            .y = shader.uniforms.eye_position.y - quad_position[lane].y,
                            .z = shader.uniforms.eye_position.z - quad_position[lane].z,
                        }
                    );

                    snx[lane] = shading_normal.x;
                    sny[lane] = shading_normal.y;
                    snz[lane] = shading_normal.z;
                    vdx[lane] = view_direction.x;
                    vdy[lane] = view_direction.y;
                    vdz[lane] = view_direction.z;
                    vdot[lane] = raster::dot(shading_normal, view_direction);
                    rough[lane] = resolved_quads[lane].perceptual_roughness;
                }

                // Wide DFG fit (scalar exp2 per lane inside), reflection and
                // octahedral encoding over all four lanes with the same
                // operation order as the scalar loop.
                simd::brdf_dfg4(vdot, rough, dfg_x, dfg_y);
                // Wide reflection and octahedral encoding over all four
                // lanes with the same operation order as the scalar loop.
                std::array<float, 4> rnx{};
                std::array<float, 4> rny{};
                std::array<float, 4> rnz{};

                simd::reflection4(snx, sny, snz, vdx, vdy, vdz, vdot, rnx, rny, rnz);
                std::array<float, 4> env_u{};
                std::array<float, 4> env_v{};
                std::array<float, 4> env_spec_u{};
                std::array<float, 4> env_spec_v{};

                simd::octahedral_encode4(snx, sny, snz, env_u, env_v);
                simd::octahedral_encode4(rnx, rny, rnz, env_spec_u, env_spec_v);
                // Irradiance is already cosine-convolved offline: sample its
                // authored level zero. Specular is already GGX-prefiltered:
                // roughness selects its authored convolution level.
                const auto do_specular = shader.uniforms.material.env_specular_scale != 0.0F;
                std::array<float, 4> spec_lods{};
                std::array<Vec3f, 4> sampled_irradiance{};
                environment->irradiance
                    .sample_trilinear_rgb_quad4(env_u, env_v, 0.0F, sampled_irradiance);
                for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                    if ((quad.visible_mask & (1U << lane)) == 0U) {
                        continue;
                    }

                    irradiance[lane] = Vec3f{
                        .x = sampled_irradiance[lane].x,
                        .y = sampled_irradiance[lane].y,
                        .z = sampled_irradiance[lane].z,
                    };
                    if (do_specular) {
                        spec_lods[lane] = pbr::env_specular_lod(
                            resolved_quads[lane].perceptual_roughness,
                            environment->specular.level_count()
                        );
                    }
                }
                if (do_specular) {
                    environment->specular.sample_trilinear_rgb_quad4_per_lane_lod(
                        env_spec_u,
                        env_spec_v,
                        spec_lods,
                        env_specular
                    );
                }

                // Clearcoat specular IBL shares the reflection UVs above but
                // is convolved for the coat roughness, so it needs its own
                // prefiltered fetch. Coat roughness is factors-only (no
                // texture channel feeds it), so every lane selects the same
                // mip and the uniform-LOD quad sampler applies.
                const auto coat_factor = pbr::saturate(shader.uniforms.material.clearcoat);
                if (coat_factor != 0.0F && do_specular) {
                    const auto coat_roughness =
                        pbr::saturate(shader.uniforms.material.clearcoat_roughness);
                    const auto coat_lod =
                        pbr::env_specular_lod(coat_roughness, environment->specular.level_count());

                    std::array<Vec3f, 4> sampled_coat{};
                    environment->specular
                        .sample_trilinear_rgb_quad4(env_spec_u, env_spec_v, coat_lod, sampled_coat);

                    std::array<float, 4> coat_rough{};
                    coat_rough.fill(coat_roughness);
                    std::array<float, 4> coat_dfg_x{};
                    std::array<float, 4> coat_dfg_y{};
                    simd::brdf_dfg4(vdot, coat_rough, coat_dfg_x, coat_dfg_y);
                    for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                        if ((quad.visible_mask & (1U << lane)) == 0U) {
                            continue;
                        }

                        coat_light[lane] = pbr::apply_coat_specular_irradiance(
                            sampled_coat[lane],
                            Vec2f{.x = coat_dfg_x[lane], .y = coat_dfg_y[lane]},
                            coat_factor,
                            shader.uniforms.material.env_specular_scale
                        );
                    }
                }
            }
            for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                if ((quad.visible_mask & (1U << lane)) == 0U) {
                    continue;
                }

                const auto shaded = shader.shade_pbr(
                    resolved_quads[lane],
                    quad_position[lane],
                    surf_normals[lane],
                    lit_quads[lane],
                    irradiance[lane],
                    env_specular[lane],
                    Vec2f{.x = dfg_x[lane], .y = dfg_y[lane]},
                    coat_light[lane]
                );
                color[quad_y + (lane >> 1U), quad_x + (lane & 1U)] = pack_channels({
                    linear_to_srgb(shaded.z) * 255.0F,
                    linear_to_srgb(shaded.y) * 255.0F,
                    linear_to_srgb(shaded.x) * 255.0F,
                    255.0F,
                });
            }
            return;
        }
        if (!shader.uniforms.solid_color_debug && shader.uniforms.texture != nullptr) {
            std::array<float, 4> u{};
            std::array<float, 4> v{};
            for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                u[lane] = quad_uv[lane].x;
                v[lane] = quad_uv[lane].y;
            }

            std::array<std::uint32_t, 4> packed{};
            shader.uniforms.texture->sample_trilinear_quad4(u, v, lod, packed);
            // Unpack, light wide with the same operation order as the
            // scalar shader math, repack. The sample→pack→unpack roundtrip
            // is idempotent on texel bytes, so this matches a
            // single-rounding float path exactly.
            //
            // Normal mapping perturbs the interpolated normals before the
            // shared normalize+dot below; without a bound map the varyings
            // flow through untouched.
            std::array<Vec3f, 4> perturbed_normals{};
            const std::array<Vec3f, 4>* normal_source = &quad_normal;
            if (shader.uniforms.normal_map != nullptr) {
                std::array<std::uint32_t, 4> packed_normals{};
                shader.uniforms.normal_map
                    ->sample_trilinear_quad4(u, v, normal_lod, packed_normals);
                // All lanes are perturbed here
                std::array<float, 4> pnx{};
                std::array<float, 4> pny{};
                std::array<float, 4> pnz{};
                std::array<float, 4> ptx{};
                std::array<float, 4> pty{};
                std::array<float, 4> ptz{};
                std::array<float, 4> ptw{};
                std::array<float, 4> pmx{};
                std::array<float, 4> pmy{};
                std::array<float, 4> pmz{};
                std::array<float, 4> pox{};
                std::array<float, 4> poy{};
                std::array<float, 4> poz{};
                for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                    pnx[lane] = quad_normal[lane].x;
                    pny[lane] = quad_normal[lane].y;
                    pnz[lane] = quad_normal[lane].z;
                    ptx[lane] = quad_tangent[lane].x;
                    pty[lane] = quad_tangent[lane].y;
                    ptz[lane] = quad_tangent[lane].z;
                    ptw[lane] = quad_tangent[lane].w;
                    pmx[lane] =
                        raster::k_byte_to_unit[(packed_normals[lane] >> 16U) & 0xFFU] * 2.0F - 1.0F;
                    pmy[lane] =
                        raster::k_byte_to_unit[(packed_normals[lane] >> 8U) & 0xFFU] * 2.0F - 1.0F;
                    pmz[lane] = raster::k_byte_to_unit[packed_normals[lane] & 0xFFU] * 2.0F - 1.0F;
                }

                simd::perturb_normals4(
                    pnx,
                    pny,
                    pnz,
                    ptx,
                    pty,
                    ptz,
                    ptw,
                    pmx,
                    pmy,
                    pmz,
                    pox,
                    poy,
                    poz
                );
                for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                    perturbed_normals[lane] = Vec3f{.x = pox[lane], .y = poy[lane], .z = poz[lane]};
                }
                normal_source = &perturbed_normals;
            }

            std::array<float, 4> red{};
            std::array<float, 4> green{};
            std::array<float, 4> blue{};
            // One normalize + dot per lane shared by the shadow slope and the
            // diffuse term.
            std::array<float, 4> ndotl{};
            std::array<float, 4> lane_sun{};
            for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                red[lane] = raster::k_byte_to_unit[(packed[lane] >> 16U) & 0xFFU];
                green[lane] = raster::k_byte_to_unit[(packed[lane] >> 8U) & 0xFFU];
                blue[lane] = raster::k_byte_to_unit[packed[lane] & 0xFFU];
                const auto normal = raster::normalize((*normal_source)[lane]);
                ndotl[lane] = raster::dot(normal, shader.uniforms.sun_direction);
                // Shadowed lanes keep ambient only: a zero scale zeroes
                // the diffuse term exactly like the scalar branch.
                const bool lit = (quad.visible_mask & (1U << lane))
                    == 0U
                    || shader.shadow_lit_dot(quad_light[lane], ndotl[lane]);
                lane_sun[lane] = lit ? shader.uniforms.sun_scale : 0.0F;
            }

            std::array<float, 4> lit_red{};
            std::array<float, 4> lit_green{};
            std::array<float, 4> lit_blue{};
            simd::apply_light_dot(
                red,
                green,
                blue,
                ndotl,
                shader.uniforms.ambient,
                lane_sun,
                lit_red,
                lit_green,
                lit_blue
            );
            simd::quantize_pack4(lit_red, lit_green, lit_blue, packed);
            for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
                if ((quad.visible_mask & (1U << lane)) == 0U) {
                    continue;
                }
                color[quad_y + (lane >> 1U), quad_x + (lane & 1U)] = packed[lane];
            }
            return;
        }

        std::array<float, 4> red{};
        std::array<float, 4> green{};
        std::array<float, 4> blue{};
        for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
            if ((quad.visible_mask & (1U << lane)) == 0U) {
                continue;
            }

            const auto shaded = shader.fragment(
                typename FloorShader<Layout>::Varyings{
                    .clip_pos = varying_a.clip_pos,
                    .uv = quad_uv[lane],
                    .normal = quad_normal[lane],
                    .position = quad_position[lane],
                    .light_clip = quad_light[lane],
                    .tangent = quad_tangent[lane],
                    .mip_lod = lod,
                    .metallic_roughness_lod = mr_lod,
                    .normal_lod = normal_lod,
                }
            );

            red[lane] = shaded.x;
            green[lane] = shaded.y;
            blue[lane] = shaded.z;
        }

        std::array<std::uint32_t, 4> packed{};
        simd::quantize_pack4(red, green, blue, packed);
        for (const auto lane : std::views::iota(std::size_t{0}, std::size_t{4})) {
            if ((quad.visible_mask & (1U << lane)) == 0U) {
                continue;
            }
            color[quad_y + (lane >> 1U), quad_x + (lane & 1U)] = packed[lane];
        }
    }
} // namespace raster::render::detail
