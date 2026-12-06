#include <algorithm>
#include <array>
#include <catch2/catch_test_macros.hpp>
#include <concepts>
#include <cstddef>
#include <cstdint>
#include <mdspan>
#include <ranges>
#include <vector>

#include "raster/memory/texture.hpp"
#include "raster/memory/texture_layout.hpp"

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc2y-extensions"
#endif

namespace {
    template <typename Mapping> concept RequiredTextureMapping =
        requires(const Mapping& mapping, Mapping::index_type row, Mapping::index_type column) {
            { mapping(row, column) } -> std::same_as<typename Mapping::index_type>;
            { mapping.required_span_size() } -> std::same_as<typename Mapping::size_type>;
            { mapping.is_unique() } -> std::same_as<bool>;
            { mapping.is_exhaustive() } -> std::same_as<bool>;
        };

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE(
        "Morton and tiled texture layout mappings are unique and in span", "[texture][layout]"
    ) {
        using Extents = std::dextents<std::size_t, 2>;
        using MortonMapping = raster::LayoutMorton::mapping<Extents>;
        using TiledMapping = raster::LayoutTiled4x4::mapping<Extents>;
        STATIC_REQUIRE(RequiredTextureMapping<MortonMapping>);
        STATIC_REQUIRE(RequiredTextureMapping<TiledMapping>);

        const Extents extents{8U, 8U};
        const MortonMapping morton{extents};
        const TiledMapping tiled{extents};
        std::vector<std::uint8_t> morton_seen(morton.required_span_size());
        std::vector<std::uint8_t> tiled_seen(tiled.required_span_size());
        for (const auto y : std::views::iota(std::size_t{0}, std::size_t{8})) {
            for (const auto x : std::views::iota(std::size_t{0}, std::size_t{8})) {
                const auto morton_index = static_cast<std::size_t>(morton(y, x));
                const auto tiled_index = static_cast<std::size_t>(tiled(y, x));
                REQUIRE(morton_index < morton_seen.size());
                REQUIRE(tiled_index < tiled_seen.size());
                REQUIRE(morton_seen[morton_index] == 0U);
                REQUIRE(tiled_seen[tiled_index] == 0U);
                morton_seen[morton_index] = 1U;
                tiled_seen[tiled_index] = 1U;
            }
        }
        REQUIRE(std::ranges::all_of(morton_seen, [](auto value) { return value == 1U; }));
        REQUIRE(std::ranges::all_of(tiled_seen, [](auto value) { return value == 1U; }));
        REQUIRE(morton.is_exhaustive());
        REQUIRE(tiled.is_exhaustive());
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("mip LOD of unit derivatives matches texture size", "[texture][mipmap]") {
        const raster::QuadDerivatives derivatives{
            .duv_dx = raster::Vec2f{.x = 1.0F, .y = 0.0F},
            .duv_dy = raster::Vec2f{.x = 0.0F, .y = 1.0F},
        };
        REQUIRE(raster::mip_lod(derivatives, 256U, 256U) == 8.0F);
        REQUIRE(raster::mip_lod(derivatives, 64U, 64U) == 6.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("bilinear channel blending rounds half up at midpoints", "[texture][filtering]") {
        raster::TgaImage image{};
        image.width = 2U;
        image.height = 2U;
        image.pixels = {0xFF000000U, 0xFFFFFFFFU, 0xFF000000U, 0xFFFFFFFFU};
        const raster::Texture2D<std::layout_right> texture{image};

        // blend(0, 255, 0.5) == 127.5 rounds to 128; blend at 0.25 gives 64.
        REQUIRE(texture.sample_trilinear(0.5F, 0.5F, 0.0F) == 0xFF808080U);
        REQUIRE(texture.sample_trilinear(0.375F, 0.5F, 0.0F) == 0xFF404040U);

        // Out-of-range U wraps: 0.125 lands on texel -0.25 (base -1 wraps to
        // the last column), 0.875 lands on texel 1.25 (base + 1 wraps to 0).
        REQUIRE(texture.sample_trilinear(0.125F, 0.5F, 0.0F) == 0xFF404040U);
        REQUIRE(texture.sample_trilinear(0.875F, 0.5F, 0.0F) == 0xFFBFBFBFU);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("sRGB transfer functions pin standard reference values", "[texture][color-space]") {
        REQUIRE(raster::srgb_to_linear(0.0F) == 0.0F);
        REQUIRE(raster::srgb_to_linear(0.04045F) > 0.0031307F);
        REQUIRE(raster::srgb_to_linear(0.04045F) < 0.0031309F);
        REQUIRE(raster::srgb_to_linear(0.5F) > 0.214040F);
        REQUIRE(raster::srgb_to_linear(0.5F) < 0.214042F);
        REQUIRE(raster::srgb_to_linear(1.0F) == 1.0F);

        REQUIRE(raster::linear_to_srgb(0.0F) == 0.0F);
        REQUIRE(raster::linear_to_srgb(0.0031308F) > 0.04044F);
        REQUIRE(raster::linear_to_srgb(0.0031308F) < 0.04046F);
        REQUIRE(raster::linear_to_srgb(0.5F) > 0.73535F);
        REQUIRE(raster::linear_to_srgb(0.5F) < 0.73537F);
        REQUIRE(raster::linear_to_srgb(1.0F) == 1.0F);
        REQUIRE(raster::srgb_to_linear(-1.0F) == 0.0F);
        REQUIRE(raster::srgb_to_linear(2.0F) == 1.0F);
        REQUIRE(raster::linear_to_srgb(-1.0F) == 0.0F);
        REQUIRE(raster::linear_to_srgb(2.0F) == 1.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("sRGB byte lookup matches the transfer function exactly", "[texture][color-space]") {
        for (std::uint32_t byte = 0U; byte < 256U; ++byte) {
            const auto encoded = static_cast<float>(byte) / 255.0F;
            REQUIRE(raster::srgb_byte_to_linear(byte) == raster::srgb_to_linear(encoded));
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("sRGB texture filters and builds mipmaps in linear light", "[texture][color-space]") {
        raster::TgaImage image{};
        image.width = 2U;
        image.height = 2U;
        image.pixels = {0xFF000000U, 0xFFFFFFFFU, 0xFFFFFFFFU, 0xFF000000U};

        const raster::Texture2D<std::layout_right> legacy{image};
        const raster::Texture2D<std::layout_right> srgb{image, raster::TextureColorSpace::Srgb};

        // Compatibility mode preserves the prior byte-space midpoint (128).
        REQUIRE(legacy.sample_trilinear(0.5F, 0.5F, 0.0F) == 0xFF808080U);
        // Correct sRGB filtering averages 0 and 1 in linear -> 0.5 linear ->
        // sRGB ~= 0.735356, which quantizes to 188 rather than 128.
        REQUIRE(srgb.sample_trilinear(0.5F, 0.5F, 0.0F) == 0xFFBCBCBCU);
        const auto linear = srgb.sample_trilinear_linear(0.5F, 0.5F, 0.0F);
        REQUIRE(linear.x == 0.5F);
        REQUIRE(linear.y == 0.5F);
        REQUIRE(linear.z == 0.5F);

        raster::TgaImage color_order_image{};
        color_order_image.width = 1U;
        color_order_image.height = 1U;
        color_order_image.pixels = {0xFF204080U};
        const raster::Texture2D<std::layout_right> color_order{
            color_order_image,
            raster::TextureColorSpace::Srgb
        };
        const auto color_order_sample = color_order.sample_trilinear_linear(0.5F, 0.5F, 0.0F);
        REQUIRE(color_order_sample.z > color_order_sample.y);
        REQUIRE(color_order_sample.y > color_order_sample.x);
        REQUIRE(color_order.sample_trilinear(0.5F, 0.5F, 0.0F) == 0xFF204080U);
        std::array<std::uint32_t, 4> color_order_quad{};
        color_order.sample_trilinear_quad4(
            {0.5F, 0.5F, 0.5F, 0.5F},
            {0.5F, 0.5F, 0.5F, 0.5F},
            0.0F,
            color_order_quad
        );
        REQUIRE(color_order_quad[0] == 0xFF204080U);

        // The generated 1x1 mip must also average in linear light and be stored
        // back as sRGB bytes, so sampling that mip gives the same midpoint.
        REQUIRE(srgb.level_count() == 2U);
        REQUIRE(srgb.level(1U).texels[0] == 0xFFBCBCBCU);
        REQUIRE(srgb.sample_trilinear(0.5F, 0.5F, 1.0F) == 0xFFBCBCBCU);
        const auto mip_linear = srgb.sample_trilinear_linear(0.5F, 0.5F, 1.0F);
        // Mip levels are stored as 8-bit sRGB, so re-decoding the quantized
        // 188 value is within one byte-step of the ideal 0.5 linear average.
        REQUIRE(mip_linear.x > 0.5F);
        REQUIRE(mip_linear.x < 0.504F);
        REQUIRE(mip_linear.y > 0.5F);
        REQUIRE(mip_linear.y < 0.504F);
        REQUIRE(mip_linear.z > 0.5F);
        REQUIRE(mip_linear.z < 0.504F);
        const auto mip_encoded = srgb.sample_trilinear(0.5F, 0.5F, 1.0F);
        REQUIRE(mip_encoded == 0xFFBCBCBCU);

        const std::array<float, 4> quad_u{0.125F, 0.375F, 0.625F, 0.875F};
        const std::array<float, 4> quad_v{0.25F, 0.5F, 0.75F, 1.25F};
        std::array<std::uint32_t, 4> quad_samples{};
        srgb.sample_trilinear_quad4(quad_u, quad_v, 0.5F, quad_samples);
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            REQUIRE(quad_samples[lane] == srgb.sample_trilinear(quad_u[lane], quad_v[lane], 0.5F));
        }
        const auto scalar_encoded = srgb.sample_trilinear(0.37F, 0.82F, 0.35F);
        std::array<std::uint32_t, 4> arbitrary_quad{};
        srgb.sample_trilinear_quad4(
            {0.37F, 0.37F, 0.37F, 0.37F},
            {0.82F, 0.82F, 0.82F, 0.82F},
            0.35F,
            arbitrary_quad
        );
        REQUIRE(arbitrary_quad[0] == scalar_encoded);

        // Alpha is linear data, not sRGB: 0/255 at a midpoint stays 127.5
        // and uses the project's existing round-half-up quantization to 128.
        raster::TgaImage alpha_image{};
        alpha_image.width = 2U;
        alpha_image.height = 1U;
        alpha_image.pixels = {0x00000000U, 0xFFFFFFFFU};
        const raster::Texture2D<std::layout_right> alpha_texture{
            alpha_image,
            raster::TextureColorSpace::Srgb,
        };
        REQUIRE(alpha_texture.sample_trilinear(0.5F, 0.5F, 0.0F) == 0x80BCBCBCU);
        REQUIRE(alpha_texture.sample_trilinear_linear(0.5F, 0.5F, 0.0F).w == 0.5F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("swizzled layouts are bijective for padded dimensions", "[texture][layout]") {
        using Extents = std::dextents<std::size_t, 2>;
        const Extents extents{5U, 7U};
        const raster::LayoutMorton::mapping<Extents> morton{extents};
        const raster::LayoutTiled4x4::mapping<Extents> tiled{extents};
        std::vector<std::uint8_t> morton_seen(morton.required_span_size());
        std::vector<std::uint8_t> tiled_seen(tiled.required_span_size());
        for (const auto y : std::views::iota(std::size_t{0}, std::size_t{5})) {
            for (const auto x : std::views::iota(std::size_t{0}, std::size_t{7})) {
                const auto mi = static_cast<std::size_t>(morton(y, x));
                const auto ti = static_cast<std::size_t>(tiled(y, x));
                REQUIRE(morton_seen[mi] == 0U);
                REQUIRE(tiled_seen[ti] == 0U);
                morton_seen[mi] = 1U;
                tiled_seen[ti] = 1U;
            }
        }
        REQUIRE(std::ranges::count(morton_seen, std::uint8_t{1}) == 35);
        REQUIRE(std::ranges::count(tiled_seen, std::uint8_t{1}) == 35);
        REQUIRE_FALSE(morton.is_exhaustive());
        REQUIRE_FALSE(tiled.is_exhaustive());
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("texture mip chain reaches 1x1 and nearest samples wrap", "[texture][mipmap]") {
        raster::TgaImage image{};
        image.width = 4;
        image.height = 4;
        image.pixels.resize(16U);
        for (const auto index : std::views::iota(std::size_t{0}, image.pixels.size())) {
            image.pixels[index] = index < 8U ? 0xFF000000U : 0xFFFFFFFFU;
        }
        const raster::Texture2D<std::layout_right> texture{image};
        REQUIRE(texture.level_count() == 3U);
        REQUIRE(texture.width(0) == 4U);
        REQUIRE(texture.height(0) == 4U);
        REQUIRE(texture.width(1) == 2U);
        REQUIRE(texture.height(1) == 2U);
        REQUIRE(texture.width(2) == 1U);
        REQUIRE(texture.height(2) == 1U);
        REQUIRE(texture.sample_nearest(0.1F, 0.1F) == 0xFF000000U);
        REQUIRE(texture.sample_nearest(1.1F, -0.9F) == 0xFF000000U);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("2x2 quad UV derivatives and mip LOD are finite", "[texture][derivatives]") {
        const std::array<raster::Vec2f, 4> uv{
            raster::Vec2f{.x = 0.0F, .y = 0.0F},
            raster::Vec2f{.x = 0.25F, .y = 0.0F},
            raster::Vec2f{.x = 0.0F, .y = 0.5F},
            raster::Vec2f{.x = 0.25F, .y = 0.5F},
        };
        const auto derivatives = raster::quad_derivatives(uv);
        REQUIRE(derivatives.duv_dx.x == 0.25F);
        REQUIRE(derivatives.duv_dx.y == 0.0F);
        REQUIRE(derivatives.duv_dy.x == 0.0F);
        REQUIRE(derivatives.duv_dy.y == 0.5F);
        REQUIRE(raster::mip_lod(derivatives, 256, 256) == 7.0F);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE(
        "mipmapped texture samples a coarser level at minification", "[texture][mipmap][render]"
    ) {
        raster::TgaImage image{};
        image.width = 64;
        image.height = 64;
        image.pixels.resize(image.width * image.height);
        for (const auto y : std::views::iota(std::size_t{0}, image.height)) {
            for (const auto x : std::views::iota(std::size_t{0}, image.width)) {
                const auto color = ((x + y) % 2U) == 0U ? 0xFFFFFFFFU : 0xFF000000U;
                image.pixels[y * image.width + x] = color;
            }
        }

        const raster::Texture2D<> texture{image};
        const std::array<raster::Vec2f, 4> minified_uv{
            raster::Vec2f{.x = 0.0F, .y = 0.0F},
            raster::Vec2f{.x = 0.5F, .y = 0.0F},
            raster::Vec2f{.x = 0.0F, .y = 0.5F},
            raster::Vec2f{.x = 0.5F, .y = 0.5F},
        };
        const auto derivatives = raster::quad_derivatives(minified_uv);
        const auto lod = raster::mip_lod(derivatives, texture.width(), texture.height());
        REQUIRE(lod == 5.0F);
        REQUIRE(texture.sample_nearest(0.1F, 0.1F) != 0xFF7F7F7FU);
        REQUIRE(texture.sample_nearest(0.1F, 0.1F, static_cast<std::size_t>(lod)) == 0xFF7F7F7FU);
        REQUIRE(texture.sample_trilinear(0.1F, 0.1F, lod) == 0xFF7F7F7FU);
        REQUIRE(texture.sample_trilinear(0.1F, 0.1F, 0.0F) != texture.sample_nearest(0.1F, 0.1F));
        REQUIRE(
            texture.sample_trilinear(0.1F, 0.1F, 100.0F)
            == texture.sample_nearest(0.1F, 0.1F, texture.level_count() - 1U)
        );
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("quad trilinear sampler matches four scalar samples", "[texture][quad][simd]") {
        // Opaque pixels so mixed alpha is 0xFF on both paths; RGB must match
        // bit-for-bit across wrap branches, mip transitions, and LOD clamps.
        raster::TgaImage image{};
        image.width = 6;
        image.height = 5;
        image.pixels.resize(image.width * image.height);
        for (std::size_t y = 0; y < image.height; ++y) {
            for (std::size_t x = 0; x < image.width; ++x) {
                const auto r = static_cast<std::uint32_t>((x * 41U + y * 17U) % 256U);
                const auto g = static_cast<std::uint32_t>((x * 13U + y * 71U) % 256U);
                const auto b = static_cast<std::uint32_t>((x * 29U + y * 53U) % 256U);
                image.pixels[y * image.width + x] = 0xFF000000U | (r << 16U) | (g << 8U) | b;
            }
        }

        const auto check_layout = [&image]<typename Layout>(raster::TextureColorSpace color_space) {
            const raster::Texture2D<Layout> texture{image, color_space};
            std::uint32_t state = 0x12345678U;
            const auto next = [&state] noexcept {
                state = state * 1'664'525U + 1'013'904'223U;
                return state;
            };
            const auto unit = [&next] noexcept {
                return static_cast<float>(next() >> 8U) * (1.0F / 16777216.0F);
            };
            const std::array<float, 5> lods{0.0F, 0.37F, 1.5F, 5.0F, 100.0F};
            for (std::size_t trial = 0; trial < 256U; ++trial) {
                std::array<float, 4> u{};
                std::array<float, 4> v{};
                for (std::size_t lane = 0; lane < 4U; ++lane) {
                    u[lane] = -1.5F + 4.0F * unit();
                    v[lane] = -1.5F + 4.0F * unit();
                }
                const float lod = lods[trial % lods.size()];
                std::array<std::uint32_t, 4> quad{};
                texture.sample_trilinear_quad4(u, v, lod, quad);
                std::array<raster::Vec4f, 4> linear_quad{};
                texture.sample_trilinear_linear_quad4(u, v, lod, linear_quad);
                std::array<raster::Vec3f, 4> rgb_quad{};
                texture.sample_trilinear_rgb_quad4(u, v, lod, rgb_quad);
                std::array<float, 4> lane_lods{
                    lods[trial % lods.size()],
                    lods[(trial + 1U) % lods.size()],
                    lods[(trial + 2U) % lods.size()],
                    lods[(trial + 3U) % lods.size()],
                };
                std::array<raster::Vec3f, 4> per_lane_rgb{};
                texture.sample_trilinear_rgb_quad4_per_lane_lod(u, v, lane_lods, per_lane_rgb);
                const std::array<float, 4> uniform_lods{lod, lod, lod, lod};
                std::array<raster::Vec3f, 4> uniform_per_lane{};
                texture
                    .sample_trilinear_rgb_quad4_per_lane_lod(u, v, uniform_lods, uniform_per_lane);
                for (std::size_t lane = 0; lane < 4U; ++lane) {
                    REQUIRE(quad[lane] == texture.sample_trilinear(u[lane], v[lane], lod));
                    const auto scalar = texture.sample_trilinear_linear(u[lane], v[lane], lod);
                    REQUIRE(linear_quad[lane] == scalar);
                    REQUIRE(rgb_quad[lane].x == scalar.x);
                    REQUIRE(rgb_quad[lane].y == scalar.y);
                    REQUIRE(rgb_quad[lane].z == scalar.z);
                    const auto lane_scalar =
                        texture.sample_trilinear_linear(u[lane], v[lane], lane_lods[lane]);
                    REQUIRE(per_lane_rgb[lane].x == lane_scalar.x);
                    REQUIRE(per_lane_rgb[lane].y == lane_scalar.y);
                    REQUIRE(per_lane_rgb[lane].z == lane_scalar.z);
                    REQUIRE(uniform_per_lane[lane].x == rgb_quad[lane].x);
                    REQUIRE(uniform_per_lane[lane].y == rgb_quad[lane].y);
                    REQUIRE(uniform_per_lane[lane].z == rgb_quad[lane].z);
                }
            }
        };
        check_layout.template operator()<std::layout_right>(
            raster::TextureColorSpace::EncodedBytes
        );
        check_layout.template operator()<raster::LayoutTiled4x4>(
            raster::TextureColorSpace::EncodedBytes
        );
        check_layout.template operator()<std::layout_right>(raster::TextureColorSpace::Srgb);
        check_layout.template operator()<raster::LayoutTiled4x4>(raster::TextureColorSpace::Srgb);
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("byte-to-unit table matches byte division exactly", "[texture][unpack]") {
        for (std::size_t byte = 0; byte < 256U; ++byte) {
            const auto expected = static_cast<float>(byte) / 255.0F;
            REQUIRE(raster::k_byte_to_unit[byte] == expected);
        }
    }
} // namespace

#if defined(__clang__)
#pragma clang diagnostic pop
#endif
