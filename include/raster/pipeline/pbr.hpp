#pragma once

#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <expected>
#include <numbers>
#include <string_view>

#include "raster/math/vec.hpp"

namespace raster::pbr {
    inline constexpr float pi = std::numbers::pi_v<float>;
    inline constexpr float minimum_alpha = 0.045F;
    inline constexpr float minimum_cosine = 1.0e-6F;

    struct Material {
        Vec3f base_color{.x = 1.0F, .y = 1.0F, .z = 1.0F}; // linear-light RGB
        float metallic{};
        float perceptual_roughness{1.0F};
        // Image-based specular weight. 0 keeps sun-only highlights; the
        // diffuse irradiance term needs no gate (a flat map reproduces the
        // legacy ambient fill exactly, pinned by test).
        float env_specular_scale{};
        // Clearcoat intensity and layer roughness. 0 keeps the legacy
        // single-layer BRDF bit-identical; the coat adds a second
        // dielectric GGX lobe (F0 = 0.04) over direct light only in this
        // slice, attenuating the base layer by (1 - Fcc * clearcoat).
        // Texture channels are factors-only for now (the MR red channel
        // stays ignored); IBL coat response is future work.
        float clearcoat{};
        float clearcoat_roughness{};
    };

    struct Parameters {
        Vec3f diffuse_color{}; // linear-light, metallic energy removed
        Vec3f f0{}; // linear-light normal-incidence reflectance
        float alpha{}; // remapped/clamped microfacet roughness
        float clearcoat_alpha{}; // remapped coat roughness
    };

    [[nodiscard]]
    inline float saturate(float value) noexcept {
        return std::clamp(value, 0.0F, 1.0F);
    }

    [[nodiscard]]
    inline float perceptual_roughness_to_alpha(float perceptual_roughness) noexcept {
        const auto roughness = saturate(perceptual_roughness);
        return std::max(roughness * roughness, minimum_alpha);
    }

    [[nodiscard]]
    inline Parameters make_metallic_roughness(
        Vec3f base_color,
        float metallic,
        float perceptual_roughness,
        float clearcoat_roughness = 0.0F
    ) noexcept {
        const auto metal = saturate(metallic);
        const auto dielectric_weight = 1.0F - metal;
        return Parameters{
            .diffuse_color =
                Vec3f{
                    .x = base_color.x * dielectric_weight,
                    .y = base_color.y * dielectric_weight,
                    .z = base_color.z * dielectric_weight,
                },
            .f0 =
                Vec3f{
                    .x = 0.04F * dielectric_weight + base_color.x * metal,
                    .y = 0.04F * dielectric_weight + base_color.y * metal,
                    .z = 0.04F * dielectric_weight + base_color.z * metal,
                },
            .alpha = perceptual_roughness_to_alpha(perceptual_roughness),
            .clearcoat_alpha = perceptual_roughness_to_alpha(clearcoat_roughness),
        };
    }

    // Isotropic Trowbridge-Reitz / GGX normal distribution function.
    // Inputs are NoH and alpha; NoH is saturated defensively.
    [[nodiscard]]
    inline float ggx_distribution(float no_h, float alpha) noexcept {
        const auto nh = saturate(no_h);
        const auto a = std::max(alpha, minimum_alpha);
        const auto alpha2 = a * a;
        const auto denominator_base = nh * nh * (alpha2 - 1.0F) + 1.0F;
        const auto denominator = pi * denominator_base * denominator_base;
        return alpha2 / denominator;
    }

    // Height-correlated Smith-GGX visibility, i.e. G/(4 NoV NoL), matching
    // Filament's real-time direct-light formulation. Returns 0 at either
    // horizon, where the direct-light cosine makes the contribution vanish.
    [[nodiscard]]
    inline float smith_ggx_correlated_visibility(float no_v, float no_l, float alpha) noexcept {
        const auto nv = saturate(no_v);
        const auto nl = saturate(no_l);
        if (nv <= 0.0F || nl <= 0.0F) {
            return 0.0F;
        }

        const auto a = std::max(alpha, minimum_alpha);
        const auto alpha2 = a * a;
        const auto lambda_v = nl * std::sqrt(nv * nv * (1.0F - alpha2) + alpha2);
        const auto lambda_l = nv * std::sqrt(nl * nl * (1.0F - alpha2) + alpha2);
        const auto denominator = lambda_v + lambda_l;
        return denominator > 0.0F ? 0.5F / denominator : 0.0F;
    }

    [[nodiscard]]
    inline float fresnel_schlick(float f0, float vo_h) noexcept {
        const auto cosine = saturate(vo_h);
        const auto one_minus_cosine = 1.0F - cosine;
        const auto x2 = one_minus_cosine * one_minus_cosine;
        const auto x4 = x2 * x2;
        const auto x5 = x4 * one_minus_cosine;
        return f0 + (1.0F - f0) * x5;
    }

    [[nodiscard]]
    inline Vec3f fresnel_schlick(Vec3f f0, float vo_h) noexcept {
        return Vec3f{
            .x = fresnel_schlick(f0.x, vo_h),
            .y = fresnel_schlick(f0.y, vo_h),
            .z = fresnel_schlick(f0.z, vo_h),
        };
    }

    // Split-sum GGX preintegrated DFG approximation (Lazarov/Karis fit).
    // Returns the scale/bias pair A,B for specular IBL:
    //     prefiltered_env * (F0 * A + B)
    // The fit takes perceptual roughness and NdotV, both saturated here.
    // It is the analytic approximation of the usual DFG LUT, avoiding a
    // second asset and texture fetch while retaining the two-term Fresnel
    // integration that Schlick-at-view-half alone omits.
    [[nodiscard]]
    inline Vec2f integrate_brdf_approx(float no_v, float perceptual_roughness) noexcept {
        const auto nv = saturate(no_v);
        const auto roughness = saturate(perceptual_roughness);
        const auto r_x = 1.0F - roughness;
        const auto r_y = 0.0425F - 0.0275F * roughness;
        const auto r_z = 1.04F - 0.572F * roughness;
        const auto r_w = -0.04F + 0.022F * roughness;
        const auto a004 = std::min(r_x * r_x, std::exp2(-9.28F * nv)) * r_x + r_y;
        return Vec2f{
            .x = std::max(-1.04F * a004 + r_z, 0.0F),
            // The compact fit can undershoot zero by a few thousandths at
            // maximum roughness; a negative DFG bias is not physical and
            // would subtract reflected energy from an HDR environment.
            .y = std::max(1.04F * a004 + r_w, 0.0F),
        };
    }

    // Applies the split-sum DFG scale/bias to a roughness-prefiltered
    // environment sample. Kept separate from shade_pbr so anchor values and
    // roughness energy behavior can be tested without renderer state.
    [[nodiscard]]
    inline Vec3f apply_split_sum_specular(
        Vec3f prefiltered_environment, Vec3f f0, Vec2f dfg, float scale = 1.0F
    ) noexcept {
        return Vec3f{
            .x = prefiltered_environment.x * (f0.x * dfg.x + dfg.y) * scale,
            .y = prefiltered_environment.y * (f0.y * dfg.x + dfg.y) * scale,
            .z = prefiltered_environment.z * (f0.z * dfg.x + dfg.y) * scale,
        };
    }

    // Clearcoat split-sum IBL: the coat-convolved prefiltered environment
    // integrated against a dielectric F0 = 0.04 DFG, weighted by the coat
    // factor. Zero coat contributes exactly +0, so the legacy path is
    // untouched when the coat is off. Coat response to direct light lives
    // in evaluate_brdf; coat attenuation of IBL diffuse is future work.
    [[nodiscard]]
    inline Vec3f apply_coat_specular_irradiance(
        Vec3f prefiltered_environment, Vec2f dfg, float clearcoat, float scale = 1.0F
    ) noexcept {
        const auto specular = apply_split_sum_specular(
            prefiltered_environment,
            Vec3f{.x = 0.04F, .y = 0.04F, .z = 0.04F},
            dfg,
            scale
        );
        return Vec3f{
            .x = specular.x * clearcoat,
            .y = specular.y * clearcoat,
            .z = specular.z * clearcoat,
        };
    }

    // Clearcoat dielectric lobe for the coated path below. Same GGX NDF
    // and height-correlated Smith visibility as the base layer (not
    // Kelemen), Schlick F0 = 0.04, base attenuated by the coat
    // transmission (1 - Fcc * clearcoat). Kept in a noinline helper so the
    // hot path pays only a saturate plus one perfectly-predicted branch
    // (coat is uniform per draw) before taking the exact legacy
    // expression; measured cost of the feature when unused is ~+2%
    // instructions at neutral cycles.
    [[nodiscard]]
    __attribute__((noinline)) inline Vec3f apply_clearcoat_layer(
        Vec3f base_brdf,
        float no_h,
        float no_v,
        float no_l,
        float vo_h,
        float clearcoat_alpha,
        float clearcoat
    ) noexcept {
        const auto coat_fresnel = fresnel_schlick(0.04F, vo_h);
        const auto base_attenuation = 1.0F - coat_fresnel * clearcoat;
        const auto coat_distribution = ggx_distribution(no_h, clearcoat_alpha);
        const auto coat_visibility = smith_ggx_correlated_visibility(no_v, no_l, clearcoat_alpha);
        const auto coat_scale = clearcoat * coat_distribution * coat_visibility * coat_fresnel;
        return Vec3f{
            .x = base_brdf.x * base_attenuation + coat_scale,
            .y = base_brdf.y * base_attenuation + coat_scale,
            .z = base_brdf.z * base_attenuation + coat_scale,
        };
    }

    // Direct Cook-Torrance metallic-roughness BRDF. `light` points from the
    // surface toward the source. Returned BRDF is not multiplied by sun
    // radiance or NoL; evaluate_direct applies both. Always inlined: this
    // is the per-fragment hot path, and the coat branch below must not
    // push it over the inline budget into a per-lane call (the coat work
    // itself stays out-of-line in apply_clearcoat_layer).
    [[nodiscard]]
    __attribute__((always_inline)) inline Vec3f evaluate_brdf(
        const Material& material, const Vec3f& normal, const Vec3f& view, const Vec3f& light
    ) noexcept {
        const auto no_l = saturate(dot(normal, light));
        const auto no_v = saturate(dot(normal, view));
        if (no_l <= 0.0F || no_v <= 0.0F) {
            return Vec3f{};
        }

        const auto half_sum = view + light;
        const auto half_length_squared = length_squared(half_sum);
        if (!(half_length_squared > 0.0F) || !std::isfinite(half_length_squared)) {
            return Vec3f{};
        }

        const auto half_vector = normalize(half_sum);
        const auto no_h = saturate(dot(normal, half_vector));
        const auto vo_h = saturate(dot(view, half_vector));
        const auto parameters = make_metallic_roughness(
            material.base_color,
            material.metallic,
            material.perceptual_roughness,
            material.clearcoat_roughness
        );

        const auto distribution = ggx_distribution(no_h, parameters.alpha);
        const auto visibility = smith_ggx_correlated_visibility(no_v, no_l, parameters.alpha);

        const auto fresnel = fresnel_schlick(parameters.f0, vo_h);
        const auto specular_scale = distribution * visibility;
        const auto diffuse_scale = 1.0F / pi;
        const auto coat = saturate(material.clearcoat);
        const auto base_brdf = Vec3f{
            .x = parameters.diffuse_color.x
                * (1.0F - fresnel.x)
                * diffuse_scale
                + fresnel.x
                * specular_scale,
            .y = parameters.diffuse_color.y
                * (1.0F - fresnel.y)
                * diffuse_scale
                + fresnel.y
                * specular_scale,
            .z = parameters.diffuse_color.z
                * (1.0F - fresnel.z)
                * diffuse_scale
                + fresnel.z
                * specular_scale,
        };

        // Uncoated fast path: base_brdf above is the exact legacy
        // expression, and the coat factor is uniform per draw, so this
        // branch predicts perfectly and existing content pays only the
        // saturate plus the branch.
        if (coat == 0.0F) {
            return base_brdf;
        }
        return apply_clearcoat_layer(
            base_brdf,
            no_h,
            no_v,
            no_l,
            vo_h,
            parameters.clearcoat_alpha,
            coat
        );
    }

    // One directional-light contribution. Shadow visibility is a scalar
    // multiplier on incident radiance, not on the BRDF or material albedo.
    // Always inlined alongside evaluate_brdf above for the same reason.
    [[nodiscard]]
    __attribute__((always_inline)) inline Vec3f evaluate_direct(
        const Material& material,
        const Vec3f& normal,
        const Vec3f& view,
        const Vec3f& light,
        Vec3f sun_radiance = Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
        float visibility = 1.0F
    ) noexcept {
        const auto no_l = saturate(dot(normal, light));
        if (no_l <= 0.0F || saturate(visibility) <= 0.0F) {
            return Vec3f{};
        }

        const auto brdf = evaluate_brdf(material, normal, view, light);
        const auto scale = no_l * saturate(visibility);
        return Vec3f{
            .x = brdf.x * sun_radiance.x * scale,
            .y = brdf.y * sun_radiance.y * scale,
            .z = brdf.z * sun_radiance.z * scale,
        };
    }

    // Octahedral direction encoding for image-based lighting without any
    // transcendental functions: maps a unit direction to [0, 1]^2 UVs with
    // a fold for the lower hemisphere. sign(0) is +1 by convention, and a
    // zero input maps to the center texel instead of dividing by zero.
    [[nodiscard]]
    inline Vec2f octahedral_encode(Vec3f direction) noexcept {
        const auto extent =
            std::fabs(direction.x) + std::fabs(direction.y) + std::fabs(direction.z);
        const auto scale = extent > 0.0F ? 1.0F / extent : 0.0F;
        const auto folded_x = direction.x * scale;
        const auto folded_y = direction.y * scale;
        const auto folded_z = direction.z * scale;
        const auto sign_x = folded_x < 0.0F ? -1.0F : 1.0F;
        const auto sign_y = folded_y < 0.0F ? -1.0F : 1.0F;
        if (folded_z >= 0.0F) {
            return Vec2f{.x = folded_x * 0.5F + 0.5F, .y = folded_y * 0.5F + 0.5F};
        }
        return Vec2f{
            .x = (1.0F - std::fabs(folded_y)) * sign_x * 0.5F + 0.5F,
            .y = (1.0F - std::fabs(folded_x)) * sign_y * 0.5F + 0.5F,
        };
    }

    // Selects a prefiltered GGX specular mip by perceptual roughness:
    // level zero is the sharp mirror environment and the last level is the
    // broadest roughness convolution. Derivative LOD is not added here:
    // roughness, not screen-space minification, defines the BRDF convolution.
    [[nodiscard]]
    inline float env_specular_lod(float perceptual_roughness, std::size_t levels) noexcept {
        if (levels == 0U) {
            return 0.0F;
        }

        const auto max_lod = static_cast<float>(levels - 1U);
        return saturate(perceptual_roughness) * max_lod;
    }

    // Combine per-draw factors with texture samples. base_linear is the
    // sRGB-decoded base-color texel; mr_linear is the linear mr texel with
    // G = roughness and B = metallic (R/A ignored, glTF convention).
    // Without an mr texture the factors are used directly (absent channels
    // default to 1, so factor * 1 == factor). Clearcoat stays factors-only:
    // no texture channel feeds it yet, so textured and untextured resolves
    // agree exactly when the factors match.
    [[nodiscard]]
    inline Material resolve_textured_material(
        const Material& factors, Vec3f base_linear, Vec3f mr_linear, bool has_mr_texture
    ) noexcept {
        const auto metallic = saturate(factors.metallic * (has_mr_texture ? mr_linear.z : 1.0f));
        const auto roughness =
            saturate(factors.perceptual_roughness * (has_mr_texture ? mr_linear.y : 1.0f));
        return Material{
            .base_color =
                Vec3f{
                    .x = saturate(factors.base_color.x * base_linear.x),
                    .y = saturate(factors.base_color.y * base_linear.y),
                    .z = saturate(factors.base_color.z * base_linear.z),
                },
            .metallic = metallic,
            .perceptual_roughness = roughness,
            .env_specular_scale = factors.env_specular_scale,
            .clearcoat = saturate(factors.clearcoat),
            .clearcoat_roughness = saturate(factors.clearcoat_roughness),
        };
    }

    enum class MaterialParseError {
        Empty,
        Malformed,
    };

    namespace detail {
        [[nodiscard]]
        inline std::string_view trim_material_text(std::string_view text) noexcept {
            while (!text.empty()
                   && (text.front()
                       == ' '
                       || text.front()
                       == '\t'
                       || text.front()
                       == '\r'
                       || text.front()
                       == '\n')) {
                text.remove_prefix(1);
            }
            while (!text.empty()
                   && (text.back()
                       == ' '
                       || text.back()
                       == '\t'
                       || text.back()
                       == '\r'
                       || text.back()
                       == '\n')) {
                text.remove_suffix(1);
            }
            return text;
        }

        [[nodiscard]]
        inline std::expected<float, MaterialParseError> parse_material_float(
            std::string_view token
        ) noexcept {
            float value{};
            const auto [end, error] = std::from_chars(
                token.data(),
                token.data() + token.size(),
                value,
                std::chars_format::general
            );
            if (error
                != std::errc{}
                || end
                != token.data()
                + token.size()
                || !std::isfinite(value)) {
                return std::unexpected{MaterialParseError::Malformed};
            }
            return value;
        }
    } // namespace detail

    // Minimal project-owned material descriptor (not MTL/glTF):
    //   base_color r g b
    //   metallic m
    //   roughness r
    // Blank lines and `#` comments ignored. Missing keys keep Material
    // defaults (white base, metallic 0, roughness 1); values saturate to
    // [0,1]. Per-face/per-group materials are out of scope: one descriptor
    // applies to the whole draw, matching the renderer's per-draw uniforms.
    [[nodiscard]]
    inline std::expected<Material, MaterialParseError> parse_material_buffer(
        std::string_view source
    ) noexcept {
        Material out{};
        bool saw_any = false;
        std::size_t offset = 0;
        while (offset < source.size()) {
            const auto newline = source.find('\n', offset);
            const auto end = newline == std::string_view::npos ? source.size() : newline;
            auto line = detail::trim_material_text(source.substr(offset, end - offset));
            offset = newline == std::string_view::npos ? source.size() : newline + 1;
            if (line.empty() || line.front() == '#') {
                continue;
            }
            if (const auto comment = line.find('#'); comment != std::string_view::npos) {
                line = detail::trim_material_text(line.substr(0, comment));
                if (line.empty()) {
                    continue;
                }
            }

            const auto separator = line.find_first_of(" \t");
            const auto keyword =
                separator == std::string_view::npos ? line : line.substr(0, separator);
            auto payload = separator == std::string_view::npos
                ? std::string_view{}
                : detail::trim_material_text(line.substr(separator + 1));
            if (keyword == "base_color") {
                std::array<float, 3> channels{};
                for (auto& channel : channels) {
                    if (payload.empty()) {
                        return std::unexpected{MaterialParseError::Malformed};
                    }

                    const auto token_end = payload.find_first_of(" \t");
                    const auto token = token_end == std::string_view::npos
                        ? payload
                        : payload.substr(0, token_end);

                    const auto parsed = detail::parse_material_float(token);
                    if (!parsed) {
                        return std::unexpected{parsed.error()};
                    }

                    channel = *parsed;
                    payload = token_end == std::string_view::npos
                        ? std::string_view{}
                        : detail::trim_material_text(payload.substr(token_end + 1));
                }
                if (!payload.empty()) {
                    return std::unexpected{MaterialParseError::Malformed};
                }

                out.base_color = Vec3f{
                    .x = saturate(channels[0]),
                    .y = saturate(channels[1]),
                    .z = saturate(channels[2]),
                };
                saw_any = true;
            } else if (
                keyword
                == "metallic"
                || keyword
                == "roughness"
                || keyword
                == "clearcoat"
                || keyword
                == "clearcoat_roughness"
            ) {
                if (payload.empty() || payload.find_first_of(" \t") != std::string_view::npos) {
                    return std::unexpected{MaterialParseError::Malformed};
                }

                const auto parsed = detail::parse_material_float(payload);
                if (!parsed) {
                    return std::unexpected{parsed.error()};
                }
                if (keyword == "metallic") {
                    out.metallic = saturate(*parsed);
                } else if (keyword == "roughness") {
                    out.perceptual_roughness = saturate(*parsed);
                } else if (keyword == "clearcoat") {
                    out.clearcoat = saturate(*parsed);
                } else {
                    out.clearcoat_roughness = saturate(*parsed);
                }
                saw_any = true;
            } else {
                return std::unexpected{MaterialParseError::Malformed};
            }
        }
        if (!saw_any) {
            return std::unexpected{MaterialParseError::Empty};
        }
        return out;
    }
} // namespace raster::pbr
