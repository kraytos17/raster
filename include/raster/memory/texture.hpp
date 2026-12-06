#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <mdspan>
#include <span>
#include <stdexcept>
#include <type_traits>
#include <vector>

#include "raster/io/tga_loader.hpp"
#include "raster/math/vec.hpp"
#include "raster/memory/texture_layout.hpp"
#include "raster/pipeline/simd_quad.hpp"

namespace raster {
    enum class TextureColorSpace {
        EncodedBytes, // legacy/data-texture mode; existing behavior unchanged
        Srgb, // decode RGB to linear before filtering; alpha/data stay linear
    };

    [[nodiscard]]
    inline float srgb_to_linear(float encoded) noexcept {
        const auto value = std::clamp(encoded, 0.0F, 1.0F);
        return value <= 0.04045F ? value / 12.92F : std::pow((value + 0.055F) / 1.055F, 2.4F);
    }

    // sRGB texels are stored as bytes. Reusing the exact transfer function
    // result for each byte avoids powf per gathered corner while remaining
    // bit-identical to srgb_to_linear(float(byte) / 255). Static storage is
    // fixed-size and allocation-free; its one-time initialization occurs on
    // first mapped sample (normally during renderer warmup).
    [[nodiscard]]
    inline float srgb_byte_to_linear(std::uint32_t byte) noexcept {
        static const auto table = [] {
            std::array<float, 256> values{};
            for (std::size_t index = 0; index < values.size(); ++index) {
                const auto encoded = static_cast<float>(index) / 255.0F;
                values[index] = srgb_to_linear(encoded);
            }
            return values;
        }();
        return table[byte & 0xFFU];
    }

    [[nodiscard]]
    inline float linear_to_srgb(float linear) noexcept {
        const auto value = std::clamp(linear, 0.0F, 1.0F);
        if (value == 0.0F || value == 1.0F) {
            return value;
        }
        return value <= 0.0031308F ? value * 12.92F
                                   : 1.055F * std::pow(value, 1.0F / 2.4F) - 0.055F;
    }

    struct TextureLevel {
        std::size_t width{};
        std::size_t height{};
        std::vector<std::uint32_t> texels{};
        // Cached float extents for the per-gather texel-coordinate scale.
        float width_f{1.0F};
        float height_f{1.0F};
    };

    // Round-half-up quantization for non-negative bounded channel values in
    // [0, 255]. Truncating (value + 0.5F) is exact for every float32 input in
    // that domain, matching std::lround without the out-of-line libm call.
    // Single home for the rounding idiom used by texture filtering and
    // color output.
    [[nodiscard]]
    inline std::uint32_t quantize_channel(float value) noexcept {
        // NOLINTNEXTLINE(bugprone-incorrect-roundings): non-negative bounded domain is exact.
        return static_cast<std::uint32_t>(value + 0.5F);
    }

    // Packs four float channels into 0xAARRGGBB with one rounding each.
    [[nodiscard]]
    inline std::uint32_t pack_channels(const std::array<float, 4>& channels) noexcept {
        std::uint32_t result = 0;
        for (std::size_t channel = 0; channel < 4U; ++channel) {
            const auto shift = static_cast<std::uint32_t>(channel * 8U);
            result |= (quantize_channel(channels[channel]) & 0xFFU) << shift;
        }
        return result;
    }

    // Byte-to-unit lookup replacing byte/255.0F divisions in the unpack
    // path. Entries are built with the same division expression, so loads
    // are bit-identical while avoiding 12 divss per quad.
    inline constexpr std::array<float, 256> k_byte_to_unit = [] {
        std::array<float, 256> table{};
        for (std::size_t byte = 0; byte < 256U; ++byte) {
            table[byte] = static_cast<float>(byte) / 255.0F;
        }
        return table;
    }();

    template <typename Layout = std::layout_right>
    class Texture2D {
    public:

        using Extents = std::dextents<std::size_t, 2>;
        using View = std::mdspan<const std::uint32_t, Extents, Layout>;

        Texture2D() = default;

        explicit Texture2D(
            const TgaImage& image, TextureColorSpace color_space = TextureColorSpace::EncodedBytes
        ) :
            width_{image.width},
            height_{image.height},
            color_space_{color_space} {
            const typename View::mapping_type mapping{Extents{height_, width_}};
            levels_.push_back(
                TextureLevel{
                    .width = width_,
                    .height = height_,
                    .texels = std::vector<std::uint32_t>(mapping.required_span_size()),
                    .width_f = static_cast<float>(width_),
                    .height_f = static_cast<float>(height_),
                }
            );
            for (std::size_t y = 0; y < height_; ++y) {
                for (std::size_t x = 0; x < width_; ++x) {
                    levels_.front().texels[mapping(y, x)] = image.pixels[y * width_ + x];
                }
            }
            build_mips();
        }

        // Builds a texture from an authored mip chain. Unlike the image
        // constructor above, this preserves every supplied level verbatim
        // rather than generating box-filtered levels. Used for offline
        // convolved irradiance and GGX-prefiltered environment assets.
        explicit Texture2D(
            std::span<const TgaImage> mip_images,
            TextureColorSpace color_space = TextureColorSpace::EncodedBytes
        ) :
            color_space_{color_space} {
            if (mip_images.empty()) {
                throw std::invalid_argument("authored texture mip chain is empty");
            }

            width_ = mip_images.front().width;
            height_ = mip_images.front().height;
            levels_.reserve(mip_images.size());
            std::size_t expected_width = width_;
            std::size_t expected_height = height_;
            for (std::size_t index = 0; index < mip_images.size(); ++index) {
                const auto& image = mip_images[index];
                if (index
                    != 0U
                    && mip_images[index - 1U].width
                    == 1U
                    && mip_images[index - 1U].height
                    == 1U) {
                    throw std::invalid_argument("authored texture mip chain has trailing levels");
                }
                if (image.width
                    == 0U
                    || image.height
                    == 0U
                    || image.height
                    > std::numeric_limits<std::size_t>::max()
                    / image.width
                    || image.width
                    != expected_width
                    || image.height
                    != expected_height
                    || image.pixels.size()
                    != image.width
                    * image.height) {
                    throw std::invalid_argument("authored texture mip dimensions are invalid");
                }

                const typename View::mapping_type mapping{Extents{image.height, image.width}};
                TextureLevel level{
                    .width = image.width,
                    .height = image.height,
                    .texels = std::vector<std::uint32_t>(mapping.required_span_size()),
                    .width_f = static_cast<float>(image.width),
                    .height_f = static_cast<float>(image.height),
                };
                for (std::size_t y = 0; y < image.height; ++y) {
                    for (std::size_t x = 0; x < image.width; ++x) {
                        level.texels[mapping(y, x)] = image.pixels[y * image.width + x];
                    }
                }

                levels_.push_back(std::move(level));
                expected_width = std::max((expected_width + 1U) / 2U, std::size_t{1U});
                expected_height = std::max((expected_height + 1U) / 2U, std::size_t{1U});
            }
            if (expected_width != 1U || expected_height != 1U) {
                throw std::invalid_argument("authored texture mip chain is incomplete");
            }
        }

        [[nodiscard]]
        std::size_t level_count() const noexcept {
            return levels_.size();
        }

        [[nodiscard]]
        TextureColorSpace color_space() const noexcept {
            return color_space_;
        }

        [[nodiscard]]
        std::size_t width(std::size_t level = 0) const noexcept {
            return levels_[std::min(level, levels_.size() - 1U)].width;
        }

        [[nodiscard]]
        std::size_t height(std::size_t level = 0) const noexcept {
            return levels_[std::min(level, levels_.size() - 1U)].height;
        }

        [[nodiscard]]
        const TextureLevel& level(std::size_t index) const noexcept {
            return levels_[index];
        }

        [[nodiscard]]
        std::uint32_t sample_nearest(float u, float v, std::size_t mip_level = 0) const noexcept {
            const auto& mip = levels_[std::min(mip_level, levels_.size() - 1U)];
            const auto wrap = [](float coordinate) noexcept {
                const auto fractional = coordinate - std::floor(coordinate);
                return std::clamp(fractional, 0.0F, 0.99999994F);
            };

            const auto x = static_cast<std::size_t>(wrap(u) * mip.width_f);
            const auto y = static_cast<std::size_t>(wrap(v) * mip.height_f);
            const typename View::mapping_type mapping{Extents{mip.height, mip.width}};
            return mip.texels[mapping(y, x)];
        }

        [[nodiscard]]
        std::uint32_t sample_trilinear(float u, float v, float lod) const noexcept {
            const auto clamped_lod = std::clamp(lod, 0.0F, static_cast<float>(levels_.size() - 1U));
            const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
            const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
            const auto fraction = clamped_lod - static_cast<float>(low_level);
            // Clamped at the smallest mip, both levels are the same object and
            // the fraction is zero, so one bilinear sample is the mix result.
            if (low_level == high_level) {
                if (color_space_ == TextureColorSpace::Srgb) {
                    const auto low = sample_bilinear_linear(u, v, low_level);
                    const std::array<float, 4> encoded{
                        linear_to_srgb(low[0]) * 255.0F,
                        linear_to_srgb(low[1]) * 255.0F,
                        linear_to_srgb(low[2]) * 255.0F,
                        low[3] * 255.0F,
                    };
                    return pack_channels(encoded);
                }
                return pack_channels(sample_bilinear_channels(u, v, low_level));
            }
            if (color_space_ == TextureColorSpace::Srgb) {
                const auto low = sample_bilinear_linear(u, v, low_level);
                const auto high = sample_bilinear_linear(u, v, high_level);
                std::array<float, 4> encoded{};
                const auto mix = [&](std::size_t channel) noexcept {
                    return low[channel] + (high[channel] - low[channel]) * fraction;
                };

                encoded[0] = linear_to_srgb(mix(0U)) * 255.0F;
                encoded[1] = linear_to_srgb(mix(1U)) * 255.0F;
                encoded[2] = linear_to_srgb(mix(2U)) * 255.0F;
                encoded[3] = mix(3U) * 255.0F;
                return pack_channels(encoded);
            }

            const auto low = sample_bilinear_channels(u, v, low_level);
            const auto high = sample_bilinear_channels(u, v, high_level);
            std::array<float, 4> mixed{};
            for (std::size_t channel = 0; channel < 4U; ++channel) {
                mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction;
            }
            return pack_channels(mixed);
        }

        // Sample the texture as linear-light RGBA. In sRGB mode, RGB is decoded
        // before bilinear/trilinear interpolation and alpha remains linear.
        // EncodedBytes mode preserves the historical byte-domain sampler.
        [[nodiscard]]
        Vec4f sample_trilinear_linear(float u, float v, float lod) const noexcept {
            const auto clamped_lod = std::clamp(lod, 0.0F, static_cast<float>(levels_.size() - 1U));
            const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
            const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
            const auto fraction = clamped_lod - static_cast<float>(low_level);
            const auto low = sample_bilinear_linear(u, v, low_level);
            if (low_level == high_level) {
                return Vec4f{
                    // Packed texels are 0xAARRGGBB, so the filtered byte
                    // channels are B,G,R,A while the public vector contract
                    // is R,G,B,A.
                    .x = low[2],
                    .y = low[1],
                    .z = low[0],
                    .w = low[3],
                };
            }

            const auto high = sample_bilinear_linear(u, v, high_level);
            return Vec4f{
                // Packed texels are 0xAARRGGBB, so the filtered byte channels
                // are B,G,R,A while the public vector contract is R,G,B,A.
                .x = low[2] + (high[2] - low[2]) * fraction,
                .y = low[1] + (high[1] - low[1]) * fraction,
                .z = low[0] + (high[0] - low[0]) * fraction,
                .w = low[3] + (high[3] - low[3]) * fraction,
            };
        }

        // Four-lane linear-light trilinear sampling for a 2x2 shading quad.
        // Corner gathering/wrapping and texel selection stay scalar and in
        // the exact scalar order; bilinear and trilinear arithmetic are then
        // performed across lanes with the same explicit multiply/add order.
        // PBR callers retain float linear samples rather than packing to
        // bytes between sampling and BRDF evaluation.
        void sample_trilinear_linear_quad4(
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            float lod,
            std::array<Vec4f, 4>& out
        ) const noexcept {
            const auto clamped_lod = std::clamp(lod, 0.0F, static_cast<float>(levels_.size() - 1U));
            const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
            const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
            const auto fraction = clamped_lod - static_cast<float>(low_level);
            std::array<std::array<float, 4>, 4> low{};
            sample_bilinear_linear_quad4(levels_[low_level], u, v, low);
            if (low_level == high_level) {
                for (std::size_t lane = 0U; lane < 4U; ++lane) {
                    out[lane] = Vec4f{
                        .x = low[2][lane],
                        .y = low[1][lane],
                        .z = low[0][lane],
                        .w = low[3][lane],
                    };
                }
                return;
            }

            std::array<std::array<float, 4>, 4> high{};
            sample_bilinear_linear_quad4(levels_[high_level], u, v, high);
            std::array<std::array<float, 4>, 4> mixed{};
            for (std::size_t channel = 0U; channel < 4U; ++channel) {
                simd::trilinear_mix4(low[channel], high[channel], fraction, mixed[channel]);
            }
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                out[lane] = Vec4f{
                    .x = mixed[2][lane],
                    .y = mixed[1][lane],
                    .z = mixed[0][lane],
                    .w = mixed[3][lane],
                };
            }
        }

        // RGB-only linear-light variant for PBR maps whose alpha is unused.
        // It keeps scalar corner selection but skips alpha decode, bilinear
        // interpolation and trilinear mixing for every quad lane.
        void sample_trilinear_rgb_quad4(
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            float lod,
            std::array<Vec3f, 4>& out
        ) const noexcept {
            const auto clamped_lod = std::clamp(lod, 0.0F, static_cast<float>(levels_.size() - 1U));
            const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
            const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
            const auto fraction = clamped_lod - static_cast<float>(low_level);

            std::array<std::array<float, 4>, 3> low{};
            sample_bilinear_rgb_quad4(levels_[low_level], u, v, low);
            if (low_level == high_level) {
                for (std::size_t lane = 0U; lane < 4U; ++lane) {
                    out[lane] = Vec3f{
                        .x = low[2][lane],
                        .y = low[1][lane],
                        .z = low[0][lane],
                    };
                }
                return;
            }

            std::array<std::array<float, 4>, 3> high{};
            sample_bilinear_rgb_quad4(levels_[high_level], u, v, high);
            std::array<std::array<float, 4>, 3> mixed{};
            for (std::size_t channel = 0U; channel < 3U; ++channel) {
                simd::trilinear_mix4(low[channel], high[channel], fraction, mixed[channel]);
            }
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                out[lane] = Vec3f{
                    .x = mixed[2][lane],
                    .y = mixed[1][lane],
                    .z = mixed[0][lane],
                };
            }
        }

        // Four-lane RGB trilinear sampling with independently selected LODs.
        // This is used by roughness-prefiltered specular IBL, where each
        // fragment's material roughness can select a different mip pair.
        // Corner selection remains scalar per lane; RGB bilinear blending is
        // shared across lanes, and alpha is never decoded or interpolated.
        void sample_trilinear_rgb_quad4_per_lane_lod(
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            const std::array<float, 4>& lods,
            std::array<Vec3f, 4>& out
        ) const noexcept {
            // Uniform roughness (no MR texture or flat MR region) yields one
            // shared LOD. Reuse the uniform quad path so those quads pay for
            // one bilinear gather per level instead of four per-lane gathers.
            if (lods[0] == lods[1] && lods[0] == lods[2] && lods[0] == lods[3]) {
                sample_trilinear_rgb_quad4(u, v, lods[0], out);
                return;
            }

            std::array<std::array<std::uint32_t, 4>, 4> low_corners{};
            std::array<std::array<std::uint32_t, 4>, 4> high_corners{};
            std::array<float, 4> low_fraction_x{};
            std::array<float, 4> low_fraction_y{};
            std::array<float, 4> high_fraction_x{};
            std::array<float, 4> high_fraction_y{};
            std::array<float, 4> lod_fraction{};
            std::array<bool, 4> single_level{};
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                const auto clamped_lod =
                    std::clamp(lods[lane], 0.0F, static_cast<float>(levels_.size() - 1U));

                const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
                const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
                lod_fraction[lane] = clamped_lod - static_cast<float>(low_level);
                single_level[lane] = low_level == high_level;
                gather_bilinear_corners(
                    levels_[low_level],
                    u[lane],
                    v[lane],
                    low_corners[lane],
                    low_fraction_x[lane],
                    low_fraction_y[lane]
                );
                if (single_level[lane]) {
                    high_corners[lane] = low_corners[lane];
                    high_fraction_x[lane] = low_fraction_x[lane];
                    high_fraction_y[lane] = low_fraction_y[lane];
                } else {
                    gather_bilinear_corners(
                        levels_[high_level],
                        u[lane],
                        v[lane],
                        high_corners[lane],
                        high_fraction_x[lane],
                        high_fraction_y[lane]
                    );
                }
            }

            // NOLINTNEXTLINE(readability-redundant-lambda-parameter-list): explicit template lambda syntax needs () for cppcheck.
            const auto decode_and_blend = [&]<bool Srgb>() noexcept {
                std::array<std::array<float, 4>, 3> low_blended{};
                std::array<std::array<float, 4>, 3> high_blended{};
                for (std::size_t channel = 0U; channel < 3U; ++channel) {
                    const auto shift = static_cast<std::uint32_t>(channel * 8U);
                    std::array<float, 4> low_v00{};
                    std::array<float, 4> low_v10{};
                    std::array<float, 4> low_v01{};
                    std::array<float, 4> low_v11{};
                    std::array<float, 4> high_v00{};
                    std::array<float, 4> high_v10{};
                    std::array<float, 4> high_v01{};
                    std::array<float, 4> high_v11{};
                    for (std::size_t lane = 0U; lane < 4U; ++lane) {
                        const auto decode = [](std::uint32_t texel, std::uint32_t channel_shift) {
                            const auto byte = (texel >> channel_shift) & 0xFFU;
                            if constexpr (Srgb) {
                                return srgb_byte_to_linear(byte);
                            } else {
                                return static_cast<float>(byte) / 255.0F;
                            }
                        };

                        low_v00[lane] = decode(low_corners[lane][0], shift);
                        low_v10[lane] = decode(low_corners[lane][1], shift);
                        low_v01[lane] = decode(low_corners[lane][2], shift);
                        low_v11[lane] = decode(low_corners[lane][3], shift);
                        high_v00[lane] = decode(high_corners[lane][0], shift);
                        high_v10[lane] = decode(high_corners[lane][1], shift);
                        high_v01[lane] = decode(high_corners[lane][2], shift);
                        high_v11[lane] = decode(high_corners[lane][3], shift);
                    }

                    simd::bilinear_blend4(
                        low_v00,
                        low_v10,
                        low_v01,
                        low_v11,
                        low_fraction_x,
                        low_fraction_y,
                        low_blended[channel]
                    );
                    simd::bilinear_blend4(
                        high_v00,
                        high_v10,
                        high_v01,
                        high_v11,
                        high_fraction_x,
                        high_fraction_y,
                        high_blended[channel]
                    );
                }
                for (std::size_t lane = 0U; lane < 4U; ++lane) {
                    std::array<float, 3> mixed{};
                    for (std::size_t channel = 0U; channel < 3U; ++channel) {
                        mixed[channel] = single_level[lane] ? low_blended[channel][lane]
                                                            : low_blended[channel][lane]
                                + (high_blended[channel][lane] - low_blended[channel][lane])
                                * lod_fraction[lane];
                    }
                    out[lane] = Vec3f{.x = mixed[2], .y = mixed[1], .z = mixed[0]};
                }
            };

            if (color_space_ == TextureColorSpace::Srgb) {
                decode_and_blend.template operator()<true>();
            } else {
                decode_and_blend.template operator()<false>();
            }
        }

        // Four-lane trilinear for one 2x2 quad: scalar gathers per lane (same
        // wrap, floor, and wrap-index operations as the single-pixel path, so
        // the same texels are fetched), then wide bilinear blend, wide level
        // mix, and one wide pack.
        void sample_trilinear_quad4(
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            float lod,
            std::array<std::uint32_t, 4>& out
        ) const noexcept {
            if (color_space_ == TextureColorSpace::Srgb) {
                for (std::size_t lane = 0; lane < 4U; ++lane) {
                    const auto linear = sample_trilinear_linear(u[lane], v[lane], lod);
                    const std::array<float, 4> encoded{
                        linear_to_srgb(linear.z) * 255.0F,
                        linear_to_srgb(linear.y) * 255.0F,
                        linear_to_srgb(linear.x) * 255.0F,
                        linear.w * 255.0F,
                    };
                    out[lane] = pack_channels(encoded);
                }
                return;
            }

            const auto clamped_lod = std::clamp(lod, 0.0F, static_cast<float>(levels_.size() - 1U));
            const auto low_level = static_cast<std::size_t>(std::floor(clamped_lod));
            const auto high_level = std::min(low_level + 1U, levels_.size() - 1U);
            const auto fraction = clamped_lod - static_cast<float>(low_level);
            const auto& low_mip = levels_[low_level];
            const auto& high_mip = levels_[high_level];

            std::array<std::array<float, 4>, 3> low_v00{};
            std::array<std::array<float, 4>, 3> low_v10{};
            std::array<std::array<float, 4>, 3> low_v01{};
            std::array<std::array<float, 4>, 3> low_v11{};
            std::array<float, 4> low_fx{};
            std::array<float, 4> low_fy{};

            std::array<std::array<float, 4>, 3> high_v00{};
            std::array<std::array<float, 4>, 3> high_v10{};
            std::array<std::array<float, 4>, 3> high_v01{};
            std::array<std::array<float, 4>, 3> high_v11{};
            std::array<float, 4> high_fx{};
            std::array<float, 4> high_fy{};
            const bool single_level = (low_level == high_level);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                std::array<std::uint32_t, 4> low_corners{};
                std::array<std::uint32_t, 4> high_corners{};
                gather_bilinear_corners(
                    low_mip,
                    u[lane],
                    v[lane],
                    low_corners,
                    low_fx[lane],
                    low_fy[lane]
                );
                if (single_level) {
                    high_corners = low_corners;
                    high_fx[lane] = low_fx[lane];
                    high_fy[lane] = low_fy[lane];
                } else {
                    gather_bilinear_corners(
                        high_mip,
                        u[lane],
                        v[lane],
                        high_corners,
                        high_fx[lane],
                        high_fy[lane]
                    );
                }
                for (std::size_t channel = 0; channel < 3U; ++channel) {
                    const auto shift = static_cast<std::uint32_t>(channel * 8U);
                    low_v00[channel][lane] = static_cast<float>((low_corners[0] >> shift) & 0xFFU);
                    low_v10[channel][lane] = static_cast<float>((low_corners[1] >> shift) & 0xFFU);
                    low_v01[channel][lane] = static_cast<float>((low_corners[2] >> shift) & 0xFFU);
                    low_v11[channel][lane] = static_cast<float>((low_corners[3] >> shift) & 0xFFU);
                    high_v00[channel][lane] =
                        static_cast<float>((high_corners[0] >> shift) & 0xFFU);
                    high_v10[channel][lane] =
                        static_cast<float>((high_corners[1] >> shift) & 0xFFU);
                    high_v01[channel][lane] =
                        static_cast<float>((high_corners[2] >> shift) & 0xFFU);
                    high_v11[channel][lane] =
                        static_cast<float>((high_corners[3] >> shift) & 0xFFU);
                }
            }

            std::array<std::array<float, 4>, 3> low_blended{};
            std::array<std::array<float, 4>, 3> high_blended{};
            std::array<std::array<float, 4>, 3> mixed{};
            for (std::size_t channel = 0; channel < 3U; ++channel) {
                simd::bilinear_blend4(
                    low_v00[channel],
                    low_v10[channel],
                    low_v01[channel],
                    low_v11[channel],
                    low_fx,
                    low_fy,
                    low_blended[channel]
                );
                simd::bilinear_blend4(
                    high_v00[channel],
                    high_v10[channel],
                    high_v01[channel],
                    high_v11[channel],
                    high_fx,
                    high_fy,
                    high_blended[channel]
                );
                simd::trilinear_mix4(
                    low_blended[channel],
                    high_blended[channel],
                    fraction,
                    mixed[channel]
                );
            }
            // mixed[0/1/2] are B/G/R (channel c packs at bits c*8).
            simd::pack_channels4(mixed[0], mixed[1], mixed[2], out);
        }

    private:

        [[nodiscard]]
        std::array<float, 4> sample_bilinear_linear(
            float u, float v, std::size_t mip_level
        ) const noexcept {
            const auto& mip = levels_[std::min(mip_level, levels_.size() - 1U)];
            std::array<std::uint32_t, 4> corners{};
            float fraction_x{};
            float fraction_y{};
            gather_bilinear_corners(mip, u, v, corners, fraction_x, fraction_y);
            const auto wx0 = 1.0F - fraction_x;
            const auto wy0 = 1.0F - fraction_y;
            const auto decode = [this](std::uint32_t texel, std::size_t channel) noexcept {
                const auto shift = static_cast<std::uint32_t>(channel * 8U);
                return color_space_ == TextureColorSpace::Srgb && channel < 3U
                    ? srgb_byte_to_linear((texel >> shift) & 0xFFU)
                    : static_cast<float>((texel >> shift) & 0xFFU) / 255.0F;
            };

            std::array<float, 4> result{};
            for (std::size_t channel = 0; channel < 4U; ++channel) {
                const auto v00 = decode(corners[0], channel);
                const auto v10 = decode(corners[1], channel);
                const auto v01 = decode(corners[2], channel);
                const auto v11 = decode(corners[3], channel);
                result[channel] = (v00 * wx0 + v10 * fraction_x)
                    * wy0
                    + (v01 * wx0 + v11 * fraction_x)
                    * fraction_y;
            }
            return result;
        }

        void sample_bilinear_linear_quad4(
            const TextureLevel& mip,
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            std::array<std::array<float, 4>, 4>& out
        ) const noexcept {
            std::array<std::array<std::uint32_t, 4>, 4> corners{};
            std::array<float, 4> fraction_x{};
            std::array<float, 4> fraction_y{};
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                gather_bilinear_corners(
                    mip,
                    u[lane],
                    v[lane],
                    corners[lane],
                    fraction_x[lane],
                    fraction_y[lane]
                );
            }
            for (std::size_t channel = 0U; channel < 4U; ++channel) {
                const auto shift = static_cast<std::uint32_t>(channel * 8U);
                std::array<float, 4> v00{};
                std::array<float, 4> v10{};
                std::array<float, 4> v01{};
                std::array<float, 4> v11{};
                for (std::size_t lane = 0U; lane < 4U; ++lane) {
                    const auto decode = [this, shift, channel](std::uint32_t texel) noexcept {
                        const auto byte = (texel >> shift) & 0xFFU;
                        return color_space_ == TextureColorSpace::Srgb && channel < 3U
                            ? srgb_byte_to_linear(byte)
                            : static_cast<float>(byte) / 255.0F;
                    };

                    v00[lane] = decode(corners[lane][0]);
                    v10[lane] = decode(corners[lane][1]);
                    v01[lane] = decode(corners[lane][2]);
                    v11[lane] = decode(corners[lane][3]);
                }
                simd::bilinear_blend4(v00, v10, v01, v11, fraction_x, fraction_y, out[channel]);
            }
        }

        void sample_bilinear_rgb_quad4(
            const TextureLevel& mip,
            const std::array<float, 4>& u,
            const std::array<float, 4>& v,
            std::array<std::array<float, 4>, 3>& out
        ) const noexcept {
            std::array<std::array<std::uint32_t, 4>, 4> corners{};
            std::array<std::int32_t, 4> base_x{};
            std::array<std::int32_t, 4> base_y{};
            std::array<float, 4> fraction_x{};
            std::array<float, 4> fraction_y{};
            simd::bilinear_coordinates4(
                u,
                v,
                mip.width_f,
                mip.height_f,
                base_x,
                base_y,
                fraction_x,
                fraction_y
            );
            for (std::size_t lane = 0U; lane < 4U; ++lane) {
                gather_bilinear_corners_from_base(mip, base_x[lane], base_y[lane], corners[lane]);
            }

            // NOLINTNEXTLINE(readability-redundant-lambda-parameter-list): explicit template lambda syntax needs () for cppcheck.
            const auto decode_and_blend = [&]<bool Srgb>() noexcept {
                for (std::size_t channel = 0U; channel < 3U; ++channel) {
                    const auto shift = static_cast<std::uint32_t>(channel * 8U);
                    std::array<float, 4> v00{};
                    std::array<float, 4> v10{};
                    std::array<float, 4> v01{};
                    std::array<float, 4> v11{};
                    for (std::size_t lane = 0U; lane < 4U; ++lane) {
                        const auto byte00 = (corners[lane][0] >> shift) & 0xFFU;
                        const auto byte10 = (corners[lane][1] >> shift) & 0xFFU;
                        const auto byte01 = (corners[lane][2] >> shift) & 0xFFU;
                        const auto byte11 = (corners[lane][3] >> shift) & 0xFFU;
                        const auto decode = [](std::uint32_t byte) noexcept {
                            if constexpr (Srgb) {
                                return srgb_byte_to_linear(byte);
                            } else {
                                return static_cast<float>(byte) / 255.0F;
                            }
                        };

                        v00[lane] = decode(byte00);
                        v10[lane] = decode(byte10);
                        v01[lane] = decode(byte01);
                        v11[lane] = decode(byte11);
                    }
                    simd::bilinear_blend4(v00, v10, v01, v11, fraction_x, fraction_y, out[channel]);
                }
            };

            if (color_space_ == TextureColorSpace::Srgb) {
                decode_and_blend.template operator()<true>();
            } else {
                decode_and_blend.template operator()<false>();
            }
        }

        // Scalar corner gather shared by the single-pixel and quad paths:
        // wrap, floor, wrap-index, and texel loads in the same order, so both
        // paths fetch the same four corners and fractions.
        void gather_bilinear_corners(
            const TextureLevel& mip,
            float u,
            float v,
            std::array<std::uint32_t, 4>& corners,
            float& fraction_x,
            float& fraction_y
        ) const noexcept {
            const auto wrap = [](float coordinate) noexcept {
                return coordinate - std::floor(coordinate);
            };

            const auto texel_x = wrap(u) * mip.width_f - 0.5F;
            const auto texel_y = wrap(v) * mip.height_f - 0.5F;
            const auto floored_x = std::floor(texel_x);
            const auto floored_y = std::floor(texel_y);
            const auto base_x = static_cast<std::int64_t>(floored_x);
            const auto base_y = static_cast<std::int64_t>(floored_y);

            fraction_x = texel_x - floored_x;
            fraction_y = texel_y - floored_y;
            gather_bilinear_corners_from_base(
                mip,
                static_cast<std::int32_t>(base_x),
                static_cast<std::int32_t>(base_y),
                corners
            );
        }

        void gather_bilinear_corners_from_base(
            const TextureLevel& mip,
            std::int32_t base_x,
            std::int32_t base_y,
            std::array<std::uint32_t, 4>& corners
        ) const noexcept {
            // base is in [-1, extent - 1] (texel is in [-0.5, extent - 0.5)),
            // so each wrap needs only one side: negatives can only be -1 and
            // base + 1 can only overflow to exactly extent.
            const auto wrap_base = [](std::int32_t base, std::size_t extent) noexcept {
                const auto signed_extent = static_cast<std::int32_t>(extent);
                return static_cast<std::size_t>(base < 0 ? base + signed_extent : base);
            };
            const auto wrap_next = [](std::int32_t base, std::size_t extent) noexcept {
                const auto signed_extent = static_cast<std::int32_t>(extent);
                const auto next = base + 1;
                return static_cast<std::size_t>(
                    next >= signed_extent ? next - signed_extent : next
                );
            };

            const auto x0 = wrap_base(base_x, mip.width);
            const auto x1 = wrap_next(base_x, mip.width);
            const auto y0 = wrap_base(base_y, mip.height);
            const auto y1 = wrap_next(base_y, mip.height);

            if constexpr (std::is_same_v<Layout, LayoutTiled4x4>) {
                // Factor the separable 4x4 tile address into x and y terms.
                // Adjacent corners share each row/column contribution, so the
                // tile divisions, tile multiplications, and in-tile offsets
                // are evaluated once per axis rather than once per corner.
                const auto tiles_x = (mip.width + 3U) / 4U;
                const auto x_offset0 = (x0 / 4U) * 16U + x0 % 4U;
                const auto x_offset1 = (x1 / 4U) * 16U + x1 % 4U;
                const auto y_offset0 = (y0 / 4U) * (tiles_x * 16U) + (y0 % 4U) * 4U;
                const auto y_offset1 = (y1 / 4U) * (tiles_x * 16U) + (y1 % 4U) * 4U;
                corners[0] = mip.texels[y_offset0 + x_offset0];
                corners[1] = mip.texels[y_offset0 + x_offset1];
                corners[2] = mip.texels[y_offset1 + x_offset0];
                corners[3] = mip.texels[y_offset1 + x_offset1];
            } else {
                const typename View::mapping_type mapping{Extents{mip.height, mip.width}};
                corners[0] = mip.texels[mapping(y0, x0)];
                corners[1] = mip.texels[mapping(y0, x1)];
                corners[2] = mip.texels[mapping(y1, x0)];
                corners[3] = mip.texels[mapping(y1, x1)];
            }
        }

        // Bilinear interpolation in float: the four corner weights are
        // non-negative and sum to 1, so each channel stays in [0, 255].
        [[nodiscard]]
        std::array<float, 4> sample_bilinear_channels(
            float u, float v, std::size_t mip_level
        ) const noexcept {
            const auto& mip = levels_[std::min(mip_level, levels_.size() - 1U)];
            std::array<std::uint32_t, 4> corners{};
            float fraction_x{};
            float fraction_y{};

            gather_bilinear_corners(mip, u, v, corners, fraction_x, fraction_y);
            const auto c00 = corners[0];
            const auto c10 = corners[1];
            const auto c01 = corners[2];
            const auto c11 = corners[3];

            // Single-pass bilinear: one rounding per channel at pack time.
            const auto wx0 = 1.0F - fraction_x;
            const auto wy0 = 1.0F - fraction_y;
            std::array<float, 4> result{};
            for (std::size_t channel = 0; channel < 4U; ++channel) {
                const auto shift = static_cast<std::uint32_t>(channel * 8U);
                const auto v00 = static_cast<float>((c00 >> shift) & 0xFFU);
                const auto v10 = static_cast<float>((c10 >> shift) & 0xFFU);
                const auto v01 = static_cast<float>((c01 >> shift) & 0xFFU);
                const auto v11 = static_cast<float>((c11 >> shift) & 0xFFU);
                result[channel] = (v00 * wx0 + v10 * fraction_x)
                    * wy0
                    + (v01 * wx0 + v11 * fraction_x)
                    * fraction_y;
            }
            return result;
        }

        void build_mips() {
            while (levels_.back().width > 1U || levels_.back().height > 1U) {
                const auto& source = levels_.back();
                const auto next_width = std::max((source.width + 1U) / 2U, std::size_t{1});
                const auto next_height = std::max((source.height + 1U) / 2U, std::size_t{1});
                const typename View::mapping_type destination_mapping{
                    Extents{next_height, next_width},
                };

                TextureLevel destination{
                    .width = next_width,
                    .height = next_height,
                    .texels = std::vector<std::uint32_t>(destination_mapping.required_span_size()),
                    .width_f = static_cast<float>(next_width),
                    .height_f = static_cast<float>(next_height),
                };

                const typename View::mapping_type source_mapping{
                    Extents{source.height, source.width},
                };
                for (std::size_t y = 0; y < next_height; ++y) {
                    for (std::size_t x = 0; x < next_width; ++x) {
                        std::array<std::uint32_t, 4> sums{};
                        std::array<float, 4> linear_sums{};
                        std::size_t sample_count = 0;
                        for (std::size_t dy = 0; dy < 2U; ++dy) {
                            for (std::size_t dx = 0; dx < 2U; ++dx) {
                                const auto source_x = std::min(x * 2U + dx, source.width - 1U);
                                const auto source_y = std::min(y * 2U + dy, source.height - 1U);
                                const auto texel =
                                    source.texels[source_mapping(source_y, source_x)];
                                for (std::size_t channel = 0; channel < 4U; ++channel) {
                                    const auto shift = static_cast<std::uint32_t>(channel * 8U);
                                    const auto byte = (texel >> shift) & 0xFFU;
                                    sums[channel] += byte;
                                    auto value = static_cast<float>(byte);
                                    if (color_space_ == TextureColorSpace::Srgb && channel < 3U) {
                                        value = srgb_byte_to_linear(byte);
                                    }
                                    linear_sums[channel] += value;
                                }
                                ++sample_count;
                            }
                        }

                        std::array<float, 4> averaged{};
                        for (std::size_t channel = 0; channel < 4U; ++channel) {
                            if (color_space_ == TextureColorSpace::Srgb && channel < 3U) {
                                averaged[channel] =
                                    linear_sums[channel] / static_cast<float>(sample_count);
                            } else if (color_space_ == TextureColorSpace::Srgb) {
                                averaged[channel] = static_cast<float>(sums[channel])
                                    / static_cast<float>(sample_count)
                                    / 255.0F;
                            } else {
                                averaged[channel] = static_cast<float>(sums[channel])
                                    / static_cast<float>(sample_count);
                            }
                        }

                        std::uint32_t result{};
                        if (color_space_ == TextureColorSpace::Srgb) {
                            for (std::size_t channel = 0; channel < 3U; ++channel) {
                                averaged[channel] = linear_to_srgb(averaged[channel]) * 255.0F;
                            }

                            averaged[3] *= 255.0F;
                            result = pack_channels(averaged);
                        } else {
                            result = 0U;
                            for (std::size_t channel = 0; channel < 4U; ++channel) {
                                result |= (sums[channel]
                                           / static_cast<std::uint32_t>(sample_count)
                                           & 0xFFU)
                                    << static_cast<std::uint32_t>(channel * 8U);
                            }
                        }
                        destination.texels[destination_mapping(y, x)] = result;
                    }
                }
                levels_.push_back(std::move(destination));
            }
        }

        std::size_t width_{};
        std::size_t height_{};
        TextureColorSpace color_space_{TextureColorSpace::EncodedBytes};
        std::vector<TextureLevel> levels_{};
    };

    // Prepared image-based-lighting inputs: diffuse stores cosine-convolved
    // irradiance divided by pi (the Lambertian factor), while specular levels
    // are GGX-prefiltered for perceptual roughness values from 0 to 1. Keeping
    // them distinct prevents ordinary box mips from masquerading as IBL.
    template <typename Layout = LayoutTiled4x4>
    struct IblEnvironment {
        Texture2D<Layout> irradiance;
        Texture2D<Layout> specular;
    };

    struct QuadDerivatives {
        Vec2f duv_dx{};
        Vec2f duv_dy{};
    };

    [[nodiscard]]
    inline QuadDerivatives quad_derivatives(const std::array<Vec2f, 4>& uv) noexcept {
        return QuadDerivatives{
            .duv_dx =
                Vec2f{
                    .x = ((uv[1].x - uv[0].x) + (uv[3].x - uv[2].x)) * 0.5F,
                    .y = ((uv[1].y - uv[0].y) + (uv[3].y - uv[2].y)) * 0.5F,
                },
            .duv_dy = Vec2f{
                .x = ((uv[2].x - uv[0].x) + (uv[3].x - uv[1].x)) * 0.5F,
                .y = ((uv[2].y - uv[0].y) + (uv[3].y - uv[1].y)) * 0.5F,
            },
        };
    }

    [[nodiscard]]
    inline float mip_lod(
        const QuadDerivatives& derivatives, std::size_t texture_width, std::size_t texture_height
    ) noexcept {
        const auto dx_x = derivatives.duv_dx.x * static_cast<float>(texture_width);
        const auto dx_y = derivatives.duv_dx.y * static_cast<float>(texture_height);
        const auto dy_x = derivatives.duv_dy.x * static_cast<float>(texture_width);
        const auto dy_y = derivatives.duv_dy.y * static_cast<float>(texture_height);
        const auto vector_length = [](float x, float y) noexcept {
            return std::sqrt(x * x + y * y);
        };

        const auto rho = std::max(vector_length(dx_x, dx_y), vector_length(dy_x, dy_y));
        return std::max(std::log2(std::max(rho, 1.0F)), 0.0F);
    }
} // namespace raster
