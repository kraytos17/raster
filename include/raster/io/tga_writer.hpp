#pragma once

#include <array>
#include <bit>
#include <cstddef>
#include <cstdint>
#include <expected>
#include <filesystem>
#include <fstream>
#include <limits>
#include <vector>

#include "raster/io/obj_loader.hpp"
#include "raster/io/tga_loader.hpp"

namespace raster {
    namespace detail {
        inline void write_u16_le(std::vector<std::byte>& out, std::uint16_t value) noexcept {
            if constexpr (std::endian::native == std::endian::big) {
                value = std::byteswap(value);
            }

            std::array<std::byte, sizeof(std::uint16_t)> raw{};
            raw = std::bit_cast<decltype(raw)>(value);
            out.push_back(raw[0]);
            out.push_back(raw[1]);
        }
    } // namespace detail

    // Serializes a native 0xAARRGGBB image as uncompressed 32-bit true-color
    // TGA (type 2) with a top-left origin, matching what parse_tga_buffer
    // accepts: B,G,R,A byte order per pixel, rows top-first. The output
    // round-trips through the loader bit-for-bit.
    [[nodiscard]]
    inline std::expected<std::vector<std::byte>, AssetError> serialize_tga(
        const TgaImage& image
    ) noexcept {
        try {
            if (image.width
                == 0U
                || image.height
                == 0U
                || image.width
                > static_cast<std::size_t>(std::numeric_limits<std::uint16_t>::max())
                || image.height
                > static_cast<std::size_t>(std::numeric_limits<std::uint16_t>::max())
                || image.pixels.size()
                != image.width
                * image.height) {
                return std::unexpected{AssetError::MalformedImage};
            }

            std::vector<std::byte> bytes{};
            bytes.reserve(18U + image.pixels.size() * 4U);
            bytes.push_back(std::byte{0}); // id length
            bytes.push_back(std::byte{0}); // no color map
            bytes.push_back(std::byte{2}); // uncompressed true-color
            for (std::size_t index = 0U; index < 5U; ++index) {
                bytes.push_back(std::byte{0}); // color map spec
            }

            bytes.push_back(std::byte{0}); // x origin
            bytes.push_back(std::byte{0});
            bytes.push_back(std::byte{0}); // y origin
            bytes.push_back(std::byte{0});

            detail::write_u16_le(bytes, static_cast<std::uint16_t>(image.width));
            detail::write_u16_le(bytes, static_cast<std::uint16_t>(image.height));
            bytes.push_back(std::byte{32}); // 32 bits per pixel
            bytes.push_back(std::byte{0x20}); // top-left origin
            for (const auto texel : image.pixels) {
                bytes.push_back(static_cast<std::byte>(texel & 0xFFU));
                bytes.push_back(static_cast<std::byte>((texel >> 8U) & 0xFFU));
                bytes.push_back(static_cast<std::byte>((texel >> 16U) & 0xFFU));
                bytes.push_back(static_cast<std::byte>((texel >> 24U) & 0xFFU));
            }
            return bytes;
        } catch (...) {
            return std::unexpected{AssetError::AllocationFailed};
        }
    }

    // Writes a native image to disk in the format above. Best-effort
    // diagnostics helper: callers decide whether failure is fatal.
    [[nodiscard]]
    inline std::expected<void, AssetError> write_tga(
        const std::filesystem::path& path, const TgaImage& image
    ) noexcept {
        const auto bytes = serialize_tga(image);
        if (!bytes) {
            return std::unexpected{bytes.error()};
        }
        try {
            std::ofstream output(path, std::ios::binary | std::ios::trunc);
            if (!output) {
                return std::unexpected{AssetError::FileNotFound};
            }
            if (!bytes->empty()) {
                // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast): ofstream::write takes char bytes.
                const auto* data = reinterpret_cast<const char*>(bytes->data());
                output.write(data, static_cast<std::streamsize>(bytes->size()));
            }

            output.close();
            if (!output) {
                return std::unexpected{AssetError::FileWriteFailed};
            }
            return {};
        } catch (...) {
            return std::unexpected{AssetError::AllocationFailed};
        }
    }
} // namespace raster
