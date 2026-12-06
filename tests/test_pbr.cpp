#include <catch2/catch_test_macros.hpp>
#include <cmath>

#include "raster/pipeline/pbr.hpp"

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc2y-extensions"
#endif

namespace {
    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("octahedral encode maps axes to exact texel centers", "[pbr][ibl]") {
        // +Z is the map center; axis directions land on edge centers with
        // the documented sign(0) == +1 convention; the zero vector is
        // guarded to the center instead of dividing by zero.
        using raster::Vec2f;
        using raster::Vec3f;
        const auto at = [](float x, float y, float z) noexcept {
            return raster::pbr::octahedral_encode(Vec3f{.x = x, .y = y, .z = z});
        };
        REQUIRE(at(0.0F, 0.0F, 1.0F) == Vec2f{.x = 0.5F, .y = 0.5F});
        REQUIRE(at(1.0F, 0.0F, 0.0F) == Vec2f{.x = 1.0F, .y = 0.5F});
        REQUIRE(at(-1.0F, 0.0F, 0.0F) == Vec2f{.x = 0.0F, .y = 0.5F});
        REQUIRE(at(0.0F, 1.0F, 0.0F) == Vec2f{.x = 0.5F, .y = 1.0F});
        REQUIRE(at(0.0F, -1.0F, 0.0F) == Vec2f{.x = 0.5F, .y = 0.0F});
        REQUIRE(at(0.0F, 0.0F, -1.0F) == Vec2f{.x = 1.0F, .y = 1.0F});
        REQUIRE(at(0.0F, 0.0F, 0.0F) == Vec2f{.x = 0.5F, .y = 0.5F});
        // Folded hemisphere stays inside the unit square for diagonals.
        const auto folded = at(0.0F, -0.70710678F, -0.70710678F);
        REQUIRE(folded.x >= 0.0F);
        REQUIRE(folded.x <= 1.0F);
        REQUIRE(folded.y >= 0.0F);
        REQUIRE(folded.y <= 1.0F);
        const auto unfolded = at(0.70710678F, 0.0F, 0.70710678F);
        REQUIRE(unfolded.x == 0.75F);
        REQUIRE(unfolded.y == 0.5F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("prefiltered GGX mip is selected by perceptual roughness", "[pbr][ibl]") {
        // The asset generator authors levels at roughness [0..1]; runtime
        // chooses the corresponding convolution, independent of screen LOD.
        REQUIRE(raster::pbr::env_specular_lod(0.0F, 7U) == 0.0F);
        REQUIRE(raster::pbr::env_specular_lod(1.0F / 6.0F, 7U) == 1.0F);
        REQUIRE(raster::pbr::env_specular_lod(0.5F, 7U) == 3.0F);
        REQUIRE(raster::pbr::env_specular_lod(1.0F, 7U) == 6.0F);
        REQUIRE(raster::pbr::env_specular_lod(2.0F, 7U) == 6.0F);
        REQUIRE(raster::pbr::env_specular_lod(-1.0F, 7U) == 0.0F);
        REQUIRE(raster::pbr::env_specular_lod(1.0F, 0U) == 0.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("split-sum DFG fit has finite pinned reference points", "[pbr][ibl][dfg]") {
        // Values from the project-canonical Lazarov/Karis analytic fit:
        // normal view at zero roughness tends to (1, 0); grazing view
        // remains finite; increasing roughness reduces A near normal and
        // raises the integrated grazing contribution B.
        const auto smooth_normal = raster::pbr::integrate_brdf_approx(1.0F, 0.0F);
        REQUIRE(std::fabs(smooth_normal.x - 0.99412708F) < 1.0e-6F);
        REQUIRE(std::fabs(smooth_normal.y - 0.00587292F) < 1.0e-6F);

        const auto rough_normal = raster::pbr::integrate_brdf_approx(1.0F, 1.0F);
        REQUIRE(std::fabs(rough_normal.x - 0.4524F) < 1.0e-6F);
        REQUIRE(rough_normal.y == 0.0F);
        REQUIRE(rough_normal.x < smooth_normal.x);

        const auto grazing = raster::pbr::integrate_brdf_approx(0.0F, 0.5F);
        REQUIRE(std::isfinite(grazing.x));
        REQUIRE(std::isfinite(grazing.y));
        REQUIRE(grazing.x >= 0.0F);
        REQUIRE(grazing.y >= 0.0F);
        REQUIRE(grazing.y > smooth_normal.y);

        const auto clamped = raster::pbr::integrate_brdf_approx(2.0F, -1.0F);
        REQUIRE(clamped == smooth_normal);

        // Applying the coefficients is the split-sum equation
        // prefiltered_env * (F0*A + B), with a separate opt-in scale.
        const auto result = raster::pbr::apply_split_sum_specular(
            raster::Vec3f{.x = 0.8F, .y = 0.6F, .z = 0.4F},
            raster::Vec3f{.x = 0.04F, .y = 0.5F, .z = 1.0F},
            raster::Vec2f{.x = 0.7F, .y = 0.1F},
            0.5F
        );
        REQUIRE(result.x == 0.8F * (0.04F * 0.7F + 0.1F) * 0.5F);
        REQUIRE(result.y == 0.6F * (0.5F * 0.7F + 0.1F) * 0.5F);
        REQUIRE(result.z == 0.4F * (1.0F * 0.7F + 0.1F) * 0.5F);
        REQUIRE(
            raster::pbr::apply_split_sum_specular(
                raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
                raster::Vec3f{.x = 0.04F, .y = 0.04F, .z = 0.04F},
                smooth_normal,
                0.0F
            )
            == raster::Vec3f{}
        );

        const auto smooth_specular = raster::pbr::apply_split_sum_specular(
            raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            raster::Vec3f{.x = 0.04F, .y = 0.04F, .z = 0.04F},
            smooth_normal
        );
        const auto rough_specular = raster::pbr::apply_split_sum_specular(
            raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            raster::Vec3f{.x = 0.04F, .y = 0.04F, .z = 0.04F},
            rough_normal
        );
        REQUIRE(smooth_specular.x > rough_specular.x);
        REQUIRE(rough_specular.x >= 0.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("clearcoat split-sum IBL matches the hand case", "[pbr][coat]") {
        // Coat IBL is prefiltered * (0.04 * A + B), weighted by the coat
        // factor and the specular scale; zero coat contributes exactly +0.
        const auto result = raster::pbr::apply_coat_specular_irradiance(
            raster::Vec3f{.x = 0.8F, .y = 0.6F, .z = 0.4F},
            raster::Vec2f{.x = 0.7F, .y = 0.1F},
            0.5F,
            2.0F
        );
        REQUIRE(result.x == 0.8F * (0.04F * 0.7F + 0.1F) * 2.0F * 0.5F);
        REQUIRE(result.y == 0.6F * (0.04F * 0.7F + 0.1F) * 2.0F * 0.5F);
        REQUIRE(result.z == 0.4F * (0.04F * 0.7F + 0.1F) * 2.0F * 0.5F);
        REQUIRE(
            raster::pbr::apply_coat_specular_irradiance(
                raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
                raster::Vec2f{.x = 0.5F, .y = 0.25F},
                0.0F
            )
            == raster::Vec3f{}
        );
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("GGX NDF is finite, positive, and peaks at the normal", "[pbr][ggx]") {
        constexpr auto alpha = 0.5F;
        const auto at_normal = raster::pbr::ggx_distribution(1.0F, alpha);
        REQUIRE(std::isfinite(at_normal));
        REQUIRE(at_normal == 1.0F / (std::numbers::pi_v<float> * alpha * alpha));
        REQUIRE(raster::pbr::ggx_distribution(0.5F, alpha) < at_normal);
        REQUIRE(raster::pbr::ggx_distribution(0.0F, alpha) > 0.0F);

        constexpr auto alpha_min = raster::pbr::minimum_alpha;
        REQUIRE(raster::pbr::perceptual_roughness_to_alpha(0.0F) == alpha_min);
        REQUIRE(raster::pbr::perceptual_roughness_to_alpha(1.0F) == 1.0F);
        REQUIRE(raster::pbr::perceptual_roughness_to_alpha(2.0F) == 1.0F);
        REQUIRE(raster::pbr::perceptual_roughness_to_alpha(-1.0F) == alpha_min);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("correlated Smith GGX visibility has analytic normal limit", "[pbr][ggx]") {
        constexpr auto alpha = 0.5F;
        const auto expected = 0.5F / (2.0F * std::sqrt(1.0F));
        REQUIRE(raster::pbr::smith_ggx_correlated_visibility(1.0F, 1.0F, alpha) == expected);
        REQUIRE(raster::pbr::smith_ggx_correlated_visibility(0.0F, 1.0F, alpha) == 0.0F);
        REQUIRE(raster::pbr::smith_ggx_correlated_visibility(1.0F, 0.0F, alpha) == 0.0F);

        const auto grazing = raster::pbr::smith_ggx_correlated_visibility(1.0e-5F, 0.8F, alpha);
        REQUIRE(std::isfinite(grazing));
        REQUIRE(grazing >= 0.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("Schlick Fresnel has exact normal and grazing limits", "[pbr][fresnel]") {
        constexpr auto f0 = 0.04F;
        REQUIRE(raster::pbr::fresnel_schlick(f0, 1.0F) == f0);
        REQUIRE(raster::pbr::fresnel_schlick(f0, 0.0F) == 1.0F);
        REQUIRE(raster::pbr::fresnel_schlick(f0, 0.5F) > f0);
        REQUIRE(raster::pbr::fresnel_schlick(f0, -2.0F) == 1.0F);
        REQUIRE(raster::pbr::fresnel_schlick(f0, 2.0F) == f0);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("metallic workflow partitions diffuse and specular energy", "[pbr][material]") {
        constexpr raster::Vec3f base{.x = 0.8F, .y = 0.4F, .z = 0.2F};
        const auto dielectric = raster::pbr::make_metallic_roughness(base, 0.0F, 0.5F);
        REQUIRE(dielectric.f0.x == 0.04F);
        REQUIRE(dielectric.f0.y == 0.04F);
        REQUIRE(dielectric.f0.z == 0.04F);
        REQUIRE(dielectric.diffuse_color.x == base.x);
        REQUIRE(dielectric.diffuse_color.y == base.y);
        REQUIRE(dielectric.diffuse_color.z == base.z);
        REQUIRE(dielectric.alpha == 0.25F);

        const auto metal = raster::pbr::make_metallic_roughness(base, 1.0F, 0.5F);
        REQUIRE(metal.f0.x == base.x);
        REQUIRE(metal.f0.y == base.y);
        REQUIRE(metal.f0.z == base.z);
        REQUIRE(metal.diffuse_color.x == 0.0F);
        REQUIRE(metal.diffuse_color.y == 0.0F);
        REQUIRE(metal.diffuse_color.z == 0.0F);

        const auto half_metal = raster::pbr::make_metallic_roughness(base, 0.5F, 0.5F);
        REQUIRE(half_metal.f0.x == 0.04F * 0.5F + base.x * 0.5F);
        REQUIRE(half_metal.f0.y == 0.04F * 0.5F + base.y * 0.5F);
        REQUIRE(half_metal.f0.z == 0.04F * 0.5F + base.z * 0.5F);
        REQUIRE(half_metal.diffuse_color.x == base.x * 0.5F);
        REQUIRE(half_metal.diffuse_color.y == base.y * 0.5F);
        REQUIRE(half_metal.diffuse_color.z == base.z * 0.5F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("GGX direct BRDF is finite and reciprocal", "[pbr][brdf]") {
        constexpr raster::pbr::Material material{
            .base_color = raster::Vec3f{.x = 0.65F, .y = 0.32F, .z = 0.12F},
            .metallic = 0.35F,
            .perceptual_roughness = 0.42F,
        };
        const raster::Vec3f normal{.x = 0.0F, .y = 0.0F, .z = 1.0F};
        const raster::Vec3f view =
            raster::normalize(raster::Vec3f{.x = 0.2F, .y = 0.1F, .z = 1.0F});
        const raster::Vec3f light =
            raster::normalize(raster::Vec3f{.x = -0.3F, .y = 0.4F, .z = 1.0F});

        const auto forward = raster::pbr::evaluate_brdf(material, normal, view, light);
        const auto reversed = raster::pbr::evaluate_brdf(material, normal, light, view);
        REQUIRE(std::isfinite(forward.x));
        REQUIRE(std::isfinite(forward.y));
        REQUIRE(std::isfinite(forward.z));
        REQUIRE(forward.x == reversed.x);
        REQUIRE(forward.y == reversed.y);
        REQUIRE(forward.z == reversed.z);

        const auto backface = raster::pbr::evaluate_direct(
            material,
            normal,
            view,
            raster::Vec3f{.x = 0.0F, .y = 0.0F, .z = -1.0F}
        );
        REQUIRE(backface.x == 0.0F);
        REQUIRE(backface.y == 0.0F);
        REQUIRE(backface.z == 0.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("white dielectric normal-incidence BRDF matches the hand case", "[pbr][brdf]") {
        constexpr raster::pbr::Material material{
            .base_color = raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            .metallic = 0.0F,
            .perceptual_roughness = 1.0F,
        };
        constexpr raster::Vec3f normal{.x = 0.0F, .y = 0.0F, .z = 1.0F};
        const auto brdf = raster::pbr::evaluate_brdf(material, normal, normal, normal);
        // Lambert diffuse is (1-F)/pi = 0.96/pi. At alpha=1,
        // D=1/pi and correlated V=1/4, so specular is 0.01/pi.
        const auto expected = 0.97F / raster::pbr::pi;
        REQUIRE(std::fabs(brdf.x - expected) < 1.0e-7F);
        REQUIRE(std::fabs(brdf.y - expected) < 1.0e-7F);
        REQUIRE(std::fabs(brdf.z - expected) < 1.0e-7F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("white dielectric clearcoat matches the hand case", "[pbr][brdf]") {
        constexpr raster::pbr::Material material{
            .base_color = raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            .metallic = 0.0F,
            .perceptual_roughness = 1.0F,
            .clearcoat = 1.0F,
            .clearcoat_roughness = 1.0F,
        };
        constexpr raster::Vec3f normal{.x = 0.0F, .y = 0.0F, .z = 1.0F};
        const auto brdf = raster::pbr::evaluate_brdf(material, normal, normal, normal);
        // Base layer is the 0.97/pi hand case, attenuated by the coat
        // transmission (1 - 0.04 * 1) = 0.96; the coat lobe is
        // D * V * F = (1/pi) * 0.25 * 0.04 = 0.01/pi at alpha = 1.
        const auto expected = 0.9412F / raster::pbr::pi;
        REQUIRE(std::fabs(brdf.x - expected) < 1.0e-7F);
        REQUIRE(std::fabs(brdf.y - expected) < 1.0e-7F);
        REQUIRE(std::fabs(brdf.z - expected) < 1.0e-7F);

        // Zero coat leaves the legacy BRDF bit-identical: factor 0 and an
        // explicitly zeroed coat agree lane-for-lane.
        constexpr raster::pbr::Material legacy{
            .base_color = raster::Vec3f{.x = 0.65F, .y = 0.32F, .z = 0.12F},
            .metallic = 0.35F,
            .perceptual_roughness = 0.42F,
        };
        constexpr raster::pbr::Material uncoated{
            .base_color = raster::Vec3f{.x = 0.65F, .y = 0.32F, .z = 0.12F},
            .metallic = 0.35F,
            .perceptual_roughness = 0.42F,
            .clearcoat = 0.0F,
            .clearcoat_roughness = 0.0F,
        };
        const raster::Vec3f view =
            raster::normalize(raster::Vec3f{.x = 0.2F, .y = 0.1F, .z = 1.0F});
        const raster::Vec3f light =
            raster::normalize(raster::Vec3f{.x = -0.3F, .y = 0.4F, .z = 1.0F});
        const auto plain = raster::pbr::evaluate_brdf(legacy, normal, view, light);
        const auto gated = raster::pbr::evaluate_brdf(uncoated, normal, view, light);
        REQUIRE(gated.x == plain.x);
        REQUIRE(gated.y == plain.y);
        REQUIRE(gated.z == plain.z);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("textured factors combine base color with G/B data channels", "[pbr][material]") {
        constexpr raster::pbr::Material factors{
            .base_color = raster::Vec3f{.x = 1.0F, .y = 0.5F, .z = 0.25F},
            .metallic = 0.5F,
            .perceptual_roughness = 0.8F,
        };
        constexpr raster::Vec3f base_linear{.x = 0.5F, .y = 0.25F, .z = 1.0F};
        // R ignored, G = roughness texel, B = metallic texel.
        constexpr raster::Vec3f mr_linear{.x = 0.0F, .y = 0.5F, .z = 1.0F};
        const auto resolved =
            raster::pbr::resolve_textured_material(factors, base_linear, mr_linear, true);
        REQUIRE(resolved.base_color.x == 0.5F);
        REQUIRE(resolved.base_color.y == 0.125F);
        REQUIRE(resolved.base_color.z == 0.25F);
        REQUIRE(resolved.metallic == 0.5F);
        REQUIRE(resolved.perceptual_roughness == 0.4F);

        const auto no_map =
            raster::pbr::resolve_textured_material(factors, base_linear, mr_linear, false);
        REQUIRE(no_map.metallic == 0.5F);
        REQUIRE(no_map.perceptual_roughness == 0.8F);
        REQUIRE(no_map.base_color.x == 0.5F);

        // Clearcoat stays factors-only: no texture channel feeds it, so the
        // resolved coat matches the factor in both modes (R ignored either
        // way), saturated into [0, 1].
        constexpr raster::pbr::Material coated_factors{
            .base_color = raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            .metallic = 0.0F,
            .perceptual_roughness = 0.5F,
            .clearcoat = 1.4F,
            .clearcoat_roughness = -0.2F,
        };
        const auto coated =
            raster::pbr::resolve_textured_material(coated_factors, base_linear, mr_linear, true);
        REQUIRE(coated.clearcoat == 1.0F);
        REQUIRE(coated.clearcoat_roughness == 0.0F);
        const auto coated_plain =
            raster::pbr::resolve_textured_material(coated_factors, base_linear, mr_linear, false);
        REQUIRE(coated_plain.clearcoat == 1.0F);
        REQUIRE(coated_plain.clearcoat_roughness == 0.0F);
        constexpr raster::pbr::Material plain_factors{
            .base_color = raster::Vec3f{.x = 1.0F, .y = 1.0F, .z = 1.0F},
            .metallic = 0.0F,
            .perceptual_roughness = 0.5F,
        };
        const auto plain_resolved =
            raster::pbr::resolve_textured_material(plain_factors, base_linear, mr_linear, true);
        REQUIRE(plain_resolved.clearcoat == 0.0F);
        REQUIRE(plain_resolved.clearcoat_roughness == 0.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("project material descriptor parses factors and rejects junk", "[pbr][material]") {
        constexpr std::string_view good =
            "# dielectric\nbase_color 1.0 0.5 0.25\nmetallic 0.2\nroughness 0.6\nclearcoat 0.8\nclearcoat_roughness 0.3\n";
        const auto material = raster::pbr::parse_material_buffer(good);
        REQUIRE(material.has_value());
        REQUIRE(material->base_color.x == 1.0F);
        REQUIRE(material->base_color.y == 0.5F);
        REQUIRE(material->base_color.z == 0.25F);
        REQUIRE(material->metallic == 0.2F);
        REQUIRE(material->perceptual_roughness == 0.6F);
        REQUIRE(material->clearcoat == 0.8F);
        REQUIRE(material->clearcoat_roughness == 0.3F);
        constexpr std::string_view clamped =
            "clearcoat 1.5\nclearcoat_roughness -0.5\nroughness 2.0\n";
        const auto clamped_material = raster::pbr::parse_material_buffer(clamped);
        REQUIRE(clamped_material.has_value());
        REQUIRE(clamped_material->clearcoat == 1.0F);
        REQUIRE(clamped_material->clearcoat_roughness == 0.0F);
        REQUIRE(clamped_material->perceptual_roughness == 1.0F);
        const auto uncoated = raster::pbr::parse_material_buffer("roughness 0.6\n");
        REQUIRE(uncoated.has_value());
        REQUIRE(uncoated->clearcoat == 0.0F);
        REQUIRE(uncoated->clearcoat_roughness == 0.0F);
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("metallic nope\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("clearcoat nope\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("clearcoat 1 2\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("metallic nan\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("roughness inf\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("base_color 0 1 nan\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("base_color 0 1\n").has_value());
        REQUIRE_FALSE(raster::pbr::parse_material_buffer("unknown 1\n").has_value());
    }
} // namespace

#if defined(__clang__)
#pragma clang diagnostic pop
#endif
