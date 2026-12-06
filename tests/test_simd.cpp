#include <algorithm>
#include <array>
#include <catch2/catch_test_macros.hpp>
#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

#include "raster/memory/texture.hpp"
#include "raster/pipeline/pbr.hpp"
#include "raster/pipeline/simd_quad.hpp"

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc2y-extensions"
#endif

namespace {
    struct DeterministicRng {
        std::uint32_t state{0x12345678U};

        [[nodiscard]]
        std::uint32_t next() noexcept {
            state = state * 1'664'525U + 1'013'904'223U;
            return state;
        }

        [[nodiscard]]
        float unit() noexcept {
            return static_cast<float>(next() >> 8U) * (1.0F / 16777216.0F);
        }

        [[nodiscard]]
        float range(float low, float high) noexcept {
            return low + (high - low) * unit();
        }
    };

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide barycentric weights match scalar exactly", "[simd][weights]") {
        if (!raster::simd::cpu_has_avx2()) {
            SUCCEED("AVX2 unavailable; wide path untestable here");
            return;
        }

        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 8> edge1{};
            std::array<float, 8> edge2{};
            for (std::size_t lane = 0; lane < 8U; ++lane) {
                edge1[lane] = rng.range(-10000000.0F, 10000000.0F);
                edge2[lane] = rng.range(-10000000.0F, 10000000.0F);
            }
            const float inv_area = (static_cast<float>(rng.next() % 1000U) + 1.0F) * 1e-6F;
            std::array<float, 8> l0{};
            std::array<float, 8> l1{};
            std::array<float, 8> l2{};
            raster::simd::barycentric_weights8(edge1, edge2, inv_area, l0, l1, l2);
            for (std::size_t lane = 0; lane < 8U; ++lane) {
                const auto expected_l0 = edge1[lane] * inv_area;
                const auto expected_l1 = edge2[lane] * inv_area;
                REQUIRE(l0[lane] == expected_l0);
                REQUIRE(l1[lane] == expected_l1);
                REQUIRE(l2[lane] == 1.0F - (expected_l0 + expected_l1));
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide color packing matches scalar quantization exactly", "[simd][pack]") {
        if (!raster::simd::cpu_has_avx2()) {
            SUCCEED("AVX2 unavailable; wide path untestable here");
            return;
        }

        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 8> red{};
            std::array<float, 8> green{};
            std::array<float, 8> blue{};
            for (std::size_t lane = 0; lane < 8U; ++lane) {
                // Include out-of-range values to pin clamping behavior.
                red[lane] = rng.range(-0.5F, 1.5F);
                green[lane] = rng.range(-0.5F, 1.5F);
                blue[lane] = rng.range(-0.5F, 1.5F);
            }
            std::array<std::uint32_t, 8> packed{};
            raster::simd::quantize_pack8(red, green, blue, packed);
            for (std::size_t lane = 0; lane < 8U; ++lane) {
                const auto clamp = [](float channel) noexcept {
                    return std::clamp(channel, 0.0F, 1.0F);
                };
                const auto expected = 0xFF000000U
                    | (raster::quantize_channel(clamp(red[lane]) * 255.0F) << 16U)
                    | (raster::quantize_channel(clamp(green[lane]) * 255.0F) << 8U)
                    | raster::quantize_channel(clamp(blue[lane]) * 255.0F);
                REQUIRE(packed[lane] == expected);
            }
        }
    }

    // NOTE: quad derivatives and mip LOD stay scalar: LOD is computed once
    // per 2x2 quad, not per pixel, so there is no wide fragment work to
    // vectorize there. The wide path covers per-pixel lanes only.

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide 4-lane packing matches scalar to_argb exactly", "[simd][pack4]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 4> red{};
            std::array<float, 4> green{};
            std::array<float, 4> blue{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                // Include out-of-range values to pin clamping behavior.
                red[lane] = rng.range(-0.5F, 1.5F);
                green[lane] = rng.range(-0.5F, 1.5F);
                blue[lane] = rng.range(-0.5F, 1.5F);
            }
            std::array<std::uint32_t, 4> packed{};
            raster::simd::quantize_pack4(red, green, blue, packed);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto clamp = [](float channel) noexcept {
                    return std::clamp(channel, 0.0F, 1.0F);
                };
                const auto expected = 0xFF000000U
                    | (raster::quantize_channel(clamp(red[lane]) * 255.0F) << 16U)
                    | (raster::quantize_channel(clamp(green[lane]) * 255.0F) << 8U)
                    | raster::quantize_channel(clamp(blue[lane]) * 255.0F);
                REQUIRE(packed[lane] == expected);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide bilinear blend matches scalar exactly", "[simd][bilinear]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 4> v00{};
            std::array<float, 4> v10{};
            std::array<float, 4> v01{};
            std::array<float, 4> v11{};
            std::array<float, 4> fx{};
            std::array<float, 4> fy{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                v00[lane] = rng.range(0.0F, 255.0F);
                v10[lane] = rng.range(0.0F, 255.0F);
                v01[lane] = rng.range(0.0F, 255.0F);
                v11[lane] = rng.range(0.0F, 255.0F);
                // Pin edge weights 0 and 1 alongside interiors.
                fx[lane] = (trial + lane) % 7U == 0U ? 0.0F
                    : (trial + lane) % 7U == 1U      ? 1.0F
                                                     : rng.unit();
                fy[lane] = (trial + lane) % 5U == 0U ? 0.0F
                    : (trial + lane) % 5U == 1U      ? 1.0F
                                                     : rng.unit();
            }
            std::array<float, 4> blended{};
            raster::simd::bilinear_blend4(v00, v10, v01, v11, fx, fy, blended);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto wx0 = 1.0F - fx[lane];
                const auto wy0 = 1.0F - fy[lane];
                const auto expected = (v00[lane] * wx0 + v10[lane] * fx[lane])
                    * wy0
                    + (v01[lane] * wx0 + v11[lane] * fx[lane])
                    * fy[lane];
                REQUIRE(blended[lane] == expected);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide reflection matches scalar exactly", "[simd][reflect]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 4> nx{};
            std::array<float, 4> ny{};
            std::array<float, 4> nz{};
            std::array<float, 4> vdx{};
            std::array<float, 4> vdy{};
            std::array<float, 4> vdz{};
            std::array<float, 4> view_dot{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                nx[lane] = rng.range(-1.0F, 1.0F);
                ny[lane] = rng.range(-1.0F, 1.0F);
                nz[lane] = rng.range(-1.0F, 1.0F);
                vdx[lane] = rng.range(-1.0F, 1.0F);
                vdy[lane] = rng.range(-1.0F, 1.0F);
                vdz[lane] = rng.range(-1.0F, 1.0F);
                view_dot[lane] = rng.range(-1.5F, 1.5F);
            }
            std::array<float, 4> rnx{};
            std::array<float, 4> rny{};
            std::array<float, 4> rnz{};
            raster::simd::reflection4(nx, ny, nz, vdx, vdy, vdz, view_dot, rnx, rny, rnz);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto twice = 2.0F * view_dot[lane];
                REQUIRE(rnx[lane] == nx[lane] * twice - vdx[lane]);
                REQUIRE(rny[lane] == ny[lane] * twice - vdy[lane]);
                REQUIRE(rnz[lane] == nz[lane] * twice - vdz[lane]);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide octahedral encode matches scalar exactly", "[simd][octahedral]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> dx{};
            std::array<float, 4> dy{};
            std::array<float, 4> dz{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                // Pin axes (exact texel centers, both signs), the -z fold,
                // the zero vector (center texel), and random interiors.
                switch ((trial + lane) % 8U) {
                    case 0U:
                        dx[lane] = 1.0F;
                        dy[lane] = 0.0F;
                        dz[lane] = 0.0F;
                        break;
                    case 1U:
                        dx[lane] = -1.0F;
                        dy[lane] = 0.0F;
                        dz[lane] = 0.0F;
                        break;
                    case 2U:
                        dx[lane] = 0.0F;
                        dy[lane] = 1.0F;
                        dz[lane] = 0.0F;
                        break;
                    case 3U:
                        dx[lane] = 0.0F;
                        dy[lane] = 0.0F;
                        dz[lane] = -1.0F;
                        break;
                    case 4U:
                        dx[lane] = 0.0F;
                        dy[lane] = 0.0F;
                        dz[lane] = 0.0F;
                        break;
                    default:
                        dx[lane] = rng.range(-1.0F, 1.0F);
                        dy[lane] = rng.range(-1.0F, 1.0F);
                        dz[lane] = rng.range(-1.0F, 1.0F);
                        break;
                }
            }
            std::array<float, 4> out_u{};
            std::array<float, 4> out_v{};
            raster::simd::octahedral_encode4(dx, dy, dz, out_u, out_v);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto expected = raster::pbr::octahedral_encode(
                    raster::Vec3f{.x = dx[lane], .y = dy[lane], .z = dz[lane]}
                );
                REQUIRE(out_u[lane] == expected.x);
                REQUIRE(out_v[lane] == expected.y);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide DFG fit matches scalar exactly", "[simd][dfg]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> view_dot{};
            std::array<float, 4> roughness{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                // Include out-of-range values to pin both saturations,
                // plus exact 0/1 boundaries.
                const auto pin = (trial + lane) % 7U;
                view_dot[lane] = pin == 0U ? 0.0F : pin == 1U ? 1.0F : rng.range(-1.5F, 1.5F);
                roughness[lane] = pin == 2U ? 0.0F : pin == 3U ? 1.0F : rng.range(-0.5F, 1.5F);
            }
            std::array<float, 4> dfg_x{};
            std::array<float, 4> dfg_y{};
            raster::simd::brdf_dfg4(view_dot, roughness, dfg_x, dfg_y);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto expected =
                    raster::pbr::integrate_brdf_approx(view_dot[lane], roughness[lane]);
                REQUIRE(dfg_x[lane] == expected.x);
                REQUIRE(dfg_y[lane] == expected.y);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide perturb matches scalar exactly", "[simd][perturb]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> nx{};
            std::array<float, 4> ny{};
            std::array<float, 4> nz{};
            std::array<float, 4> tx{};
            std::array<float, 4> ty{};
            std::array<float, 4> tz{};
            std::array<float, 4> tw{};
            std::array<float, 4> mx{};
            std::array<float, 4> my{};
            std::array<float, 4> mz{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                // Pin degenerate inputs: zero tangent (zero axis), zero
                // normal, zero map, and the flat (0,0,1) map that must
                // reproduce the input normal.
                switch ((trial + lane) % 8U) {
                    case 0U:
                        tx[lane] = 0.0F;
                        ty[lane] = 0.0F;
                        tz[lane] = 0.0F;
                        break;
                    default:
                        tx[lane] = rng.range(-1.0F, 1.0F);
                        ty[lane] = rng.range(-1.0F, 1.0F);
                        tz[lane] = rng.range(-1.0F, 1.0F);
                        break;
                }
                nx[lane] = (trial + lane) % 11U == 0U ? 0.0F : rng.range(-1.0F, 1.0F);
                ny[lane] = nx[lane] == 0.0F ? 0.0F : rng.range(-1.0F, 1.0F);
                nz[lane] = nx[lane] == 0.0F ? 0.0F : rng.range(-1.0F, 1.0F);
                tw[lane] = (trial + lane) % 2U == 0U ? 1.0F : -1.0F;
                if ((trial + lane) % 5U == 0U) {
                    mx[lane] = 0.0F;
                    my[lane] = 0.0F;
                    mz[lane] = 1.0F;
                } else if ((trial + lane) % 5U == 1U) {
                    mx[lane] = 0.0F;
                    my[lane] = 0.0F;
                    mz[lane] = 0.0F;
                } else {
                    mx[lane] = rng.range(-1.0F, 1.0F);
                    my[lane] = rng.range(-1.0F, 1.0F);
                    mz[lane] = rng.range(-1.0F, 1.0F);
                }
            }
            std::array<float, 4> ox{};
            std::array<float, 4> oy{};
            std::array<float, 4> oz{};
            raster::simd::perturb_normals4(nx, ny, nz, tx, ty, tz, tw, mx, my, mz, ox, oy, oz);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto axis =
                    raster::normalize(raster::Vec3f{.x = tx[lane], .y = ty[lane], .z = tz[lane]});
                const auto bitangent =
                    raster::cross(raster::Vec3f{.x = nx[lane], .y = ny[lane], .z = nz[lane]}, axis)
                    * tw[lane];
                const auto expected = raster::normalize(
                    raster::Vec3f{
                        .x = axis.x * mx[lane] + bitangent.x * my[lane] + nx[lane] * mz[lane],
                        .y = axis.y * mx[lane] + bitangent.y * my[lane] + ny[lane] * mz[lane],
                        .z = axis.z * mx[lane] + bitangent.z * my[lane] + nz[lane] * mz[lane],
                    }
                );
                REQUIRE(ox[lane] == expected.x);
                REQUIRE(oy[lane] == expected.y);
                REQUIRE(oz[lane] == expected.z);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide trilinear mix matches scalar exactly", "[simd][mix]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 256U; ++trial) {
            std::array<float, 4> low{};
            std::array<float, 4> high{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                low[lane] = rng.range(0.0F, 255.0F);
                high[lane] = rng.range(0.0F, 255.0F);
            }
            const float fraction = trial % 3U == 0U ? 0.0F : trial % 3U == 1U ? 1.0F : rng.unit();
            std::array<float, 4> mixed{};
            raster::simd::trilinear_mix4(low, high, fraction, mixed);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                REQUIRE(mixed[lane] == low[lane] + (high[lane] - low[lane]) * fraction);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide channel packing matches pack_channels exactly", "[simd][packch]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> c0{};
            std::array<float, 4> c1{};
            std::array<float, 4> c2{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                // Byte-range blends incl. exact .5 boundaries and near ties.
                const auto pick = [&rng, trial, lane] {
                    switch ((trial + lane) % 6U) {
                        case 0:
                            return 127.5F;
                        case 1:
                            return 0.0F;
                        case 2:
                            return 255.0F;
                        case 3:
                            return 127.49999F;
                        case 4:
                            return 0.49999F;
                        default:
                            return rng.range(0.0F, 255.0F);
                    }
                };
                c0[lane] = pick();
                c1[lane] = pick();
                c2[lane] = pick();
            }
            std::array<std::uint32_t, 4> packed{};
            raster::simd::pack_channels4(c0, c1, c2, packed);
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const std::array<float, 4> channels{c0[lane], c1[lane], c2[lane], 255.0F};
                REQUIRE(packed[lane] == raster::pack_channels(channels));
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("streaming fill matches scalar fill exactly", "[simd][streamfill]") {
        DeterministicRng rng{};
        const std::array<std::size_t, 8> sizes{0U, 1U, 3U, 4U, 5U, 17U, 1000U, 100'000U};
        for (const auto count : sizes) {
            const auto value = rng.next();
            // Offset by one element to force 4-byte-but-not-16-byte alignment.
            std::vector<std::uint32_t> wide(count + 1U, 0xDEADBEEFU);
            std::vector<std::uint32_t> reference(count + 1U, 0xDEADBEEFU);
            raster::simd::stream_fill_u32(std::span<std::uint32_t>{wide.data() + 1U, count}, value);
            std::ranges::fill(reference.begin() + 1, reference.end(), value);
            REQUIRE(wide == reference);
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("wide light application matches scalar exactly", "[simd][light]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> red{};
            std::array<float, 4> green{};
            std::array<float, 4> blue{};
            std::array<float, 4> nx{};
            std::array<float, 4> ny{};
            std::array<float, 4> nz{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                red[lane] = rng.range(0.0F, 1.0F);
                green[lane] = rng.range(0.0F, 1.0F);
                blue[lane] = rng.range(0.0F, 1.0F);
                // Include zero, near-zero, and unit normals alongside randoms.
                const auto pick = trial % 5U;
                if (pick == 0U && lane == 0U) {
                    nx[lane] = 0.0F;
                    ny[lane] = 0.0F;
                    nz[lane] = 0.0F;
                } else if (pick == 1U && lane == 1U) {
                    nx[lane] = 1e-20F;
                    ny[lane] = 0.0F;
                    nz[lane] = 0.0F;
                } else if (pick == 2U) {
                    nx[lane] = 0.0F;
                    ny[lane] = 0.6F;
                    nz[lane] = 0.8F;
                } else {
                    nx[lane] = rng.range(-1.0F, 1.0F);
                    ny[lane] = rng.range(-1.0F, 1.0F);
                    nz[lane] = rng.range(-1.0F, 1.0F);
                }
            }
            constexpr float sun_x = 0.0F;
            constexpr float sun_y = 0.6F;
            constexpr float sun_z = 0.8F;
            constexpr float ambient = 0.4F;
            // Mixed per-lane scales pin the shadow path (0 = ambient only)
            // alongside the lit path with the same helper.
            const std::array<float, 4> sun_scale{0.6F, 0.0F, 0.6F, 0.0F};
            std::array<float, 4> out_red{};
            std::array<float, 4> out_green{};
            std::array<float, 4> out_blue{};
            raster::simd::apply_light4(
                red,
                green,
                blue,
                nx,
                ny,
                nz,
                sun_x,
                sun_y,
                sun_z,
                ambient,
                sun_scale,
                out_red,
                out_green,
                out_blue
            );
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto dot_nn = nx[lane] * nx[lane] + ny[lane] * ny[lane] + nz[lane] * nz[lane];
                const auto len = std::sqrt(dot_nn);
                // NOTE: scalar division n/len rewritten as n*(1/len) is NOT
                // bit-identical; the reference below must use division to
                // match both the shader and the wide helper.
                const auto hx = len == 0.0F ? 0.0F : nx[lane] / len;
                const auto hy = len == 0.0F ? 0.0F : ny[lane] / len;
                const auto hz = len == 0.0F ? 0.0F : nz[lane] / len;
                const auto diffuse = std::max(hx * sun_x + hy * sun_y + hz * sun_z, 0.0F);
                const auto gain = ambient + diffuse * sun_scale[lane];
                REQUIRE(out_red[lane] == red[lane] * gain);
                REQUIRE(out_green[lane] == green[lane] * gain);
                REQUIRE(out_blue[lane] == blue[lane] * gain);
            }
        }
    }

    // NOLINTNEXTLINE(clang-diagnostic-c2y-extensions): Catch2 uses __COUNTER__ for registration.
    TEST_CASE("precomputed-dot lighting matches full lighting exactly", "[simd][light]") {
        DeterministicRng rng{};
        for (std::size_t trial = 0; trial < 512U; ++trial) {
            std::array<float, 4> red{};
            std::array<float, 4> green{};
            std::array<float, 4> blue{};
            std::array<float, 4> nx{};
            std::array<float, 4> ny{};
            std::array<float, 4> nz{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                red[lane] = rng.range(0.0F, 1.0F);
                green[lane] = rng.range(0.0F, 1.0F);
                blue[lane] = rng.range(0.0F, 1.0F);
                const auto pick = trial % 5U;
                if (pick == 0U && lane == 0U) {
                    nx[lane] = 0.0F;
                    ny[lane] = 0.0F;
                    nz[lane] = 0.0F;
                } else if (pick == 1U && lane == 1U) {
                    nx[lane] = 1e-20F;
                    ny[lane] = 0.0F;
                    nz[lane] = 0.0F;
                } else if (pick == 2U) {
                    nx[lane] = 0.0F;
                    ny[lane] = 0.6F;
                    nz[lane] = 0.8F;
                } else {
                    nx[lane] = rng.range(-1.0F, 1.0F);
                    ny[lane] = rng.range(-1.0F, 1.0F);
                    nz[lane] = rng.range(-1.0F, 1.0F);
                }
            }
            const float sun_x = rng.range(-1.0F, 1.0F);
            const float sun_y = rng.range(-1.0F, 1.0F);
            const float sun_z = rng.range(-1.0F, 1.0F);
            constexpr float ambient = 0.4F;
            const std::array<float, 4> sun_scale{0.6F, 0.0F, 0.6F, 0.0F};
            // Scalar normalize + dot with the same operation order the quad
            // shader uses when sharing one dot between shadow and diffuse.
            std::array<float, 4> dot{};
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                const auto dot_nn = nx[lane] * nx[lane] + ny[lane] * ny[lane] + nz[lane] * nz[lane];
                const auto len = std::sqrt(dot_nn);
                const auto hx = len == 0.0F ? 0.0F : nx[lane] / len;
                const auto hy = len == 0.0F ? 0.0F : ny[lane] / len;
                const auto hz = len == 0.0F ? 0.0F : nz[lane] / len;
                dot[lane] = hx * sun_x + hy * sun_y + hz * sun_z;
            }
            std::array<float, 4> full_red{};
            std::array<float, 4> full_green{};
            std::array<float, 4> full_blue{};
            raster::simd::apply_light4(
                red,
                green,
                blue,
                nx,
                ny,
                nz,
                sun_x,
                sun_y,
                sun_z,
                ambient,
                sun_scale,
                full_red,
                full_green,
                full_blue
            );
            std::array<float, 4> dot_red{};
            std::array<float, 4> dot_green{};
            std::array<float, 4> dot_blue{};
            raster::simd::apply_light_dot(
                red,
                green,
                blue,
                dot,
                ambient,
                sun_scale,
                dot_red,
                dot_green,
                dot_blue
            );
            for (std::size_t lane = 0; lane < 4U; ++lane) {
                REQUIRE(dot_red[lane] == full_red[lane]);
                REQUIRE(dot_green[lane] == full_green[lane]);
                REQUIRE(dot_blue[lane] == full_blue[lane]);
            }
        }
    }
} // namespace

#if defined(__clang__)
#pragma clang diagnostic pop
#endif
