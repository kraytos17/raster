#pragma once

#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <span>

// SIMD backend selection by processor architecture. Only x86-64 currently
// provides vectorized kernels (AVX2); every other architecture uses the
// scalar baseline below, which is bit-identical by construction.
// RASTER_SIMD_FORCE_SCALAR overrides to the baseline.
#if defined(RASTER_SIMD_FORCE_SCALAR)
#define RASTER_SIMD_BACKEND_SCALAR 1
#elif defined(__x86_64__)
#define RASTER_SIMD_BACKEND_X86_64 1
#include <immintrin.h>
#elif defined(__aarch64__) || defined(__ARM_NEON)
// NEON kernels are future work; the scalar baseline below covers ARM.
#define RASTER_SIMD_BACKEND_ARM 1
#include <arm_neon.h>
#else
#define RASTER_SIMD_BACKEND_SCALAR 1
#endif

#if defined(RASTER_SIMD_BACKEND_X86_64)
#include <cstring>
#else
#include <algorithm>
#include <cmath>
#include <cstddef>
#endif

namespace raster::simd {
    // Runtime AVX2 detection with process-wide caching. All wide helpers
    // below require AVX2; callers must check this first and use the scalar
    // path otherwise so one binary runs on any x86-64 CPU.
    [[nodiscard]]
    inline bool cpu_has_avx2() noexcept {
#if defined(RASTER_SIMD_BACKEND_X86_64)
        static const bool cached = [] {
            __builtin_cpu_init();
            return __builtin_cpu_supports("avx2") != 0;
        }();
        return cached;
#else
        return false;
#endif
    }

    // Four-lane bilinear coordinate setup matching the scalar order exactly:
    // wrap = x-floor(x); texel = wrap*extent - .5; base=floor(texel);
    // fraction=texel-base. The caller uses these bases for scalar wrapped
    // address calculation and texel loads. AVX2 is runtime-gated so this
    // helper keeps the project's baseline x86-64 compatibility.
#if defined(RASTER_SIMD_BACKEND_X86_64)
    __attribute__((target("avx2"))) inline void bilinear_coordinates4_avx2(
        const std::array<float, 4>& u,
        const std::array<float, 4>& v,
        float width,
        float height,
        std::array<std::int32_t, 4>& base_x,
        std::array<std::int32_t, 4>& base_y,
        std::array<float, 4>& fraction_x,
        std::array<float, 4>& fraction_y
    ) noexcept {
        const __m128 input_u = _mm_loadu_ps(u.data());
        const __m128 input_v = _mm_loadu_ps(v.data());
        const __m128 wrap_u = _mm_sub_ps(input_u, _mm_floor_ps(input_u));
        const __m128 wrap_v = _mm_sub_ps(input_v, _mm_floor_ps(input_v));
        const __m128 half = _mm_set1_ps(0.5F);
        const __m128 texel_x = _mm_sub_ps(_mm_mul_ps(wrap_u, _mm_set1_ps(width)), half);
        const __m128 texel_y = _mm_sub_ps(_mm_mul_ps(wrap_v, _mm_set1_ps(height)), half);
        const __m128 floor_x = _mm_floor_ps(texel_x);
        const __m128 floor_y = _mm_floor_ps(texel_y);
        const __m128i integer_x = _mm_cvttps_epi32(floor_x);
        const __m128i integer_y = _mm_cvttps_epi32(floor_y);

        std::memcpy(base_x.data(), &integer_x, sizeof(integer_x));
        std::memcpy(base_y.data(), &integer_y, sizeof(integer_y));
        _mm_storeu_ps(fraction_x.data(), _mm_sub_ps(texel_x, floor_x));
        _mm_storeu_ps(fraction_y.data(), _mm_sub_ps(texel_y, floor_y));
    }
#endif

    inline void bilinear_coordinates4(
        const std::array<float, 4>& u,
        const std::array<float, 4>& v,
        float width,
        float height,
        std::array<std::int32_t, 4>& base_x,
        std::array<std::int32_t, 4>& base_y,
        std::array<float, 4>& fraction_x,
        std::array<float, 4>& fraction_y
    ) noexcept {
#if defined(RASTER_SIMD_BACKEND_X86_64)
        if (cpu_has_avx2()) {
            bilinear_coordinates4_avx2(u, v, width, height, base_x, base_y, fraction_x, fraction_y);
            return;
        }
#endif
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            const auto wrapped_u = u[lane] - std::floor(u[lane]);
            const auto wrapped_v = v[lane] - std::floor(v[lane]);
            const auto texel_x = wrapped_u * width - 0.5F;
            const auto texel_y = wrapped_v * height - 0.5F;
            const auto floored_x = std::floor(texel_x);
            const auto floored_y = std::floor(texel_y);

            base_x[lane] = static_cast<std::int32_t>(floored_x);
            base_y[lane] = static_cast<std::int32_t>(floored_y);
            fraction_x[lane] = texel_x - floored_x;
            fraction_y[lane] = texel_y - floored_y;
        }
    }

#if defined(RASTER_SIMD_BACKEND_X86_64)
    // Eight-lane barycentric weights matching the scalar derivation exactly:
    // l0 = e1 * inv_area, l1 = e2 * inv_area, l2 = 1 - (l0 + l1), with the
    // same operation order, so results are bit-identical to scalar code.
    // Lanes hold two horizontally adjacent 2x2 quads: lanes 0-3 are the left
    // quad's corners (TL, TR, BL, BR) and lanes 4-7 the right quad's.
    __attribute__((target("avx2"))) inline void barycentric_weights8(
        const std::array<float, 8>& edge1,
        const std::array<float, 8>& edge2,
        float inv_area,
        std::array<float, 8>& l0,
        std::array<float, 8>& l1,
        std::array<float, 8>& l2
    ) noexcept {
        const __m256 e1 = _mm256_loadu_ps(edge1.data());
        const __m256 e2 = _mm256_loadu_ps(edge2.data());
        const __m256 inv = _mm256_set1_ps(inv_area);
        const __m256 w0 = _mm256_mul_ps(e1, inv);
        const __m256 w1 = _mm256_mul_ps(e2, inv);
        const __m256 w2 = _mm256_sub_ps(_mm256_set1_ps(1.0F), _mm256_add_ps(w0, w1));
        _mm256_storeu_ps(l0.data(), w0);
        _mm256_storeu_ps(l1.data(), w1);
        _mm256_storeu_ps(l2.data(), w2);
    }

    namespace detail {
        // Lane-count-preserving vector types shared by the wide helpers.
        // GNU vector_size works on GCC and Clang with no guards; the scalar
        // fallback below never names them.
        using f32x8 = float __attribute__((vector_size(32)));
        using i32x8 = std::int32_t __attribute__((vector_size(32)));
        using f32x4 = float __attribute__((vector_size(16)));
        using i32x4 = std::int32_t __attribute__((vector_size(16)));
    } // namespace detail

    // Eight-lane sRGB packing matching to_argb exactly: clamp to [0, 1],
    // scale by 255, round half up, pack 0xFFRRGGBB. The truncating conversion
    // is __builtin_convertvector (C-cast semantics, same cvttps2dq instruction
    // on both compilers); shifts and ors are lane-wise integer ops.
    __attribute__((target("avx2"))) inline void quantize_pack8(
        const std::array<float, 8>& red,
        const std::array<float, 8>& green,
        const std::array<float, 8>& blue,
        std::array<std::uint32_t, 8>& out
    ) noexcept {
        const detail::f32x8 zero = _mm256_setzero_ps();
        const detail::f32x8 one = _mm256_set1_ps(1.0F);
        const detail::f32x8 scale = _mm256_set1_ps(255.0F);
        const detail::f32x8 half = _mm256_set1_ps(0.5F);
        // Inlined per channel (rather than a lambda returning the vector) so
        // no vector crosses a function boundary without AVX enabled.
        const detail::f32x8 clamped_red =
            _mm256_min_ps(_mm256_max_ps(_mm256_loadu_ps(red.data()), zero), one);
        const detail::f32x8 clamped_green =
            _mm256_min_ps(_mm256_max_ps(_mm256_loadu_ps(green.data()), zero), one);
        const detail::f32x8 clamped_blue =
            _mm256_min_ps(_mm256_max_ps(_mm256_loadu_ps(blue.data()), zero), one);
        const detail::i32x8 quantized_red = __builtin_convertvector(
            _mm256_add_ps(_mm256_mul_ps(clamped_red, scale), half),
            detail::i32x8
        );
        const detail::i32x8 quantized_green = __builtin_convertvector(
            _mm256_add_ps(_mm256_mul_ps(clamped_green, scale), half),
            detail::i32x8
        );
        const detail::i32x8 quantized_blue = __builtin_convertvector(
            _mm256_add_ps(_mm256_mul_ps(clamped_blue, scale), half),
            detail::i32x8
        );

        detail::i32x8 packed = (quantized_red << 16) | (quantized_green << 8) | quantized_blue;
        packed |= static_cast<std::int32_t>(0xFF000000U);
        static_assert(sizeof(packed) == 8U * sizeof(std::uint32_t));
        std::memcpy(out.data(), &packed, sizeof(packed));
    }

    // Four-lane variant for a single 2x2 quad.
    inline void quantize_pack4(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        std::array<std::uint32_t, 4>& out
    ) noexcept {
        const detail::f32x4 zero = _mm_setzero_ps();
        const detail::f32x4 one = _mm_set1_ps(1.0F);
        const detail::f32x4 scale = _mm_set1_ps(255.0F);
        const detail::f32x4 half = _mm_set1_ps(0.5F);
        const auto quantize = [&](detail::f32x4 value) noexcept {
            const detail::f32x4 clamped = _mm_min_ps(_mm_max_ps(value, zero), one);
            return __builtin_convertvector(
                _mm_add_ps(_mm_mul_ps(clamped, scale), half),
                detail::i32x4
            );
        };

        detail::i32x4 packed = (quantize(_mm_loadu_ps(red.data())) << 16)
            | (quantize(_mm_loadu_ps(green.data())) << 8)
            | quantize(_mm_loadu_ps(blue.data()));

        packed |= static_cast<std::int32_t>(0xFF000000U);
        static_assert(sizeof(packed) == 4U * sizeof(std::uint32_t));
        std::memcpy(out.data(), &packed, sizeof(packed));
    }

    // Four-lane bilinear blend with the exact scalar operation order:
    // out = (v00 * (1 - fx) + v10 * fx) * (1 - fy)
    //     + (v01 * (1 - fx) + v11 * fx) * fy, one channel at a time.
    inline void bilinear_blend4(
        const std::array<float, 4>& v00,
        const std::array<float, 4>& v10,
        const std::array<float, 4>& v01,
        const std::array<float, 4>& v11,
        const std::array<float, 4>& fx,
        const std::array<float, 4>& fy,
        std::array<float, 4>& out
    ) noexcept {
        const __m128 one = _mm_set1_ps(1.0F);
        const __m128 fx_vec = _mm_loadu_ps(fx.data());
        const __m128 fy_vec = _mm_loadu_ps(fy.data());
        const __m128 wx0 = _mm_sub_ps(one, fx_vec);
        const __m128 wy0 = _mm_sub_ps(one, fy_vec);
        const __m128 top = _mm_add_ps(
            _mm_mul_ps(_mm_loadu_ps(v00.data()), wx0),
            _mm_mul_ps(_mm_loadu_ps(v10.data()), fx_vec)
        );
        const __m128 bottom = _mm_add_ps(
            _mm_mul_ps(_mm_loadu_ps(v01.data()), wx0),
            _mm_mul_ps(_mm_loadu_ps(v11.data()), fx_vec)
        );
        _mm_storeu_ps(out.data(), _mm_add_ps(_mm_mul_ps(top, wy0), _mm_mul_ps(bottom, fy_vec)));
    }

    // Four-lane trilinear level mix: out = low + (high - low) * fraction.
    // The fraction is a per-quad scalar broadcast.
    inline void trilinear_mix4(
        const std::array<float, 4>& low,
        const std::array<float, 4>& high,
        float fraction,
        std::array<float, 4>& out
    ) noexcept {
        const __m128 frac = _mm_set1_ps(fraction);
        _mm_storeu_ps(
            out.data(),
            _mm_add_ps(
                _mm_loadu_ps(low.data()),
                _mm_mul_ps(_mm_sub_ps(_mm_loadu_ps(high.data()), _mm_loadu_ps(low.data())), frac)
            )
        );
    }

    // Four-lane IBL reflection: r = n * (2 * view_dot) - view, with the
    // same multiply/subtract order as the scalar loop in scene_quad.hpp.
    // SSE2-only.
    inline void reflection4(
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        const std::array<float, 4>& vdx,
        const std::array<float, 4>& vdy,
        const std::array<float, 4>& vdz,
        const std::array<float, 4>& view_dot,
        std::array<float, 4>& rnx,
        std::array<float, 4>& rny,
        std::array<float, 4>& rnz
    ) noexcept {
        const __m128 two = _mm_mul_ps(_mm_loadu_ps(view_dot.data()), _mm_set1_ps(2.0F));
        _mm_storeu_ps(
            rnx.data(),
            _mm_sub_ps(_mm_mul_ps(_mm_loadu_ps(nx.data()), two), _mm_loadu_ps(vdx.data()))
        );
        _mm_storeu_ps(
            rny.data(),
            _mm_sub_ps(_mm_mul_ps(_mm_loadu_ps(ny.data()), two), _mm_loadu_ps(vdy.data()))
        );
        _mm_storeu_ps(
            rnz.data(),
            _mm_sub_ps(_mm_mul_ps(_mm_loadu_ps(nz.data()), two), _mm_loadu_ps(vdz.data()))
        );
    }

    // Four-lane octahedral direction encoding matching pbr::octahedral_encode
    // exactly: extent = |x|+|y|+|z| in the same add order, the same divide
    // for the scale (1/extent, 0 for a zero vector), sign(0) == +1 (cmplt
    // against +0 matches `< 0.0F`, including for -0.0), and the same upper
    // versus folded-lower hemisphere blend (cmpge matches `>= 0.0F`). SSE2
    // only: selections use and/andnot/or rather than blendvps.
    inline void octahedral_encode4(
        const std::array<float, 4>& dx,
        const std::array<float, 4>& dy,
        const std::array<float, 4>& dz,
        std::array<float, 4>& out_u,
        std::array<float, 4>& out_v
    ) noexcept {
        const __m128 abs_mask = _mm_castsi128_ps(_mm_set1_epi32(0x7FFFFFFF));
        const __m128 zero = _mm_setzero_ps();
        const __m128 one = _mm_set1_ps(1.0F);
        const __m128 half = _mm_set1_ps(0.5F);
        const auto select = [&](__m128 mask, __m128 if_true, __m128 if_false) noexcept {
            return _mm_or_ps(_mm_and_ps(mask, if_true), _mm_andnot_ps(mask, if_false));
        };

        const __m128 dir_x = _mm_loadu_ps(dx.data());
        const __m128 dir_y = _mm_loadu_ps(dy.data());
        const __m128 dir_z = _mm_loadu_ps(dz.data());
        const __m128 fabs_x = _mm_and_ps(dir_x, abs_mask);
        const __m128 fabs_y = _mm_and_ps(dir_y, abs_mask);
        const __m128 fabs_z = _mm_and_ps(dir_z, abs_mask);
        const __m128 extent = _mm_add_ps(_mm_add_ps(fabs_x, fabs_y), fabs_z);
        const __m128 scale = select(_mm_cmpgt_ps(extent, zero), _mm_div_ps(one, extent), zero);
        const __m128 folded_x = _mm_mul_ps(dir_x, scale);
        const __m128 folded_y = _mm_mul_ps(dir_y, scale);
        const __m128 folded_z = _mm_mul_ps(dir_z, scale);
        const __m128 sign_x = select(_mm_cmplt_ps(folded_x, zero), _mm_set1_ps(-1.0F), one);
        const __m128 sign_y = select(_mm_cmplt_ps(folded_y, zero), _mm_set1_ps(-1.0F), one);
        const __m128 upper_u = _mm_add_ps(_mm_mul_ps(folded_x, half), half);
        const __m128 upper_v = _mm_add_ps(_mm_mul_ps(folded_y, half), half);
        const __m128 lower_u = _mm_add_ps(
            _mm_mul_ps(_mm_mul_ps(_mm_sub_ps(one, _mm_and_ps(folded_y, abs_mask)), sign_x), half),
            half
        );
        const __m128 lower_v = _mm_add_ps(
            _mm_mul_ps(_mm_mul_ps(_mm_sub_ps(one, _mm_and_ps(folded_x, abs_mask)), sign_y), half),
            half
        );

        const __m128 upper_hemisphere = _mm_cmpge_ps(folded_z, zero);
        _mm_storeu_ps(out_u.data(), select(upper_hemisphere, upper_u, lower_u));
        _mm_storeu_ps(out_v.data(), select(upper_hemisphere, upper_v, lower_v));
    }

    // Four-lane tangent-space normal perturbation matching
    // FloorShader::perturb_normal exactly: normalize the tangent xyz (a
    // zero-length tangent stays zero via masked divide, mirroring the
    // scalar zero branch), cross with the interpolated normal, scale the
    // bitangent by handedness, combine with the map sample in the same
    // multiply/add order, and normalize the result. SSE2-only.
    inline void perturb_normals4(
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        const std::array<float, 4>& tx,
        const std::array<float, 4>& ty,
        const std::array<float, 4>& tz,
        const std::array<float, 4>& tw,
        const std::array<float, 4>& mx,
        const std::array<float, 4>& my,
        const std::array<float, 4>& mz,
        std::array<float, 4>& ox,
        std::array<float, 4>& oy,
        std::array<float, 4>& oz
    ) noexcept {
        const __m128 zero = _mm_setzero_ps();
        const auto normalize =
            [&](__m128 vx, __m128 vy, __m128 vz, __m128& ox, __m128& oy, __m128& oz) noexcept {
            const __m128 len_sq =
                _mm_add_ps(_mm_add_ps(_mm_mul_ps(vx, vx), _mm_mul_ps(vy, vy)), _mm_mul_ps(vz, vz));

            const __m128 len = _mm_sqrt_ps(len_sq);
            const __m128 nonzero = _mm_cmpneq_ps(len, zero);
            ox = _mm_and_ps(_mm_div_ps(vx, len), nonzero);
            oy = _mm_and_ps(_mm_div_ps(vy, len), nonzero);
            oz = _mm_and_ps(_mm_div_ps(vz, len), nonzero);
        };

        __m128 ax{};
        __m128 ay{};
        __m128 az{};
        normalize(
            _mm_loadu_ps(tx.data()),
            _mm_loadu_ps(ty.data()),
            _mm_loadu_ps(tz.data()),
            ax,
            ay,
            az
        );

        const __m128 handed = _mm_loadu_ps(tw.data());
        const __m128 in_x = _mm_loadu_ps(nx.data());
        const __m128 in_y = _mm_loadu_ps(ny.data());
        const __m128 in_z = _mm_loadu_ps(nz.data());
        const __m128 map_x = _mm_loadu_ps(mx.data());
        const __m128 map_y = _mm_loadu_ps(my.data());
        const __m128 map_z = _mm_loadu_ps(mz.data());
        const __m128 bit_x =
            _mm_mul_ps(_mm_sub_ps(_mm_mul_ps(in_y, az), _mm_mul_ps(in_z, ay)), handed);
        const __m128 bit_y =
            _mm_mul_ps(_mm_sub_ps(_mm_mul_ps(in_z, ax), _mm_mul_ps(in_x, az)), handed);
        const __m128 bit_z =
            _mm_mul_ps(_mm_sub_ps(_mm_mul_ps(in_x, ay), _mm_mul_ps(in_y, ax)), handed);

        const __m128 comb_x = _mm_add_ps(
            _mm_add_ps(_mm_mul_ps(ax, map_x), _mm_mul_ps(bit_x, map_y)),
            _mm_mul_ps(in_x, map_z)
        );
        const __m128 comb_y = _mm_add_ps(
            _mm_add_ps(_mm_mul_ps(ay, map_x), _mm_mul_ps(bit_y, map_y)),
            _mm_mul_ps(in_y, map_z)
        );
        const __m128 comb_z = _mm_add_ps(
            _mm_add_ps(_mm_mul_ps(az, map_x), _mm_mul_ps(bit_z, map_y)),
            _mm_mul_ps(in_z, map_z)
        );

        __m128 out_x{};
        __m128 out_y{};
        __m128 out_z{};
        normalize(comb_x, comb_y, comb_z, out_x, out_y, out_z);
        _mm_storeu_ps(ox.data(), out_x);
        _mm_storeu_ps(oy.data(), out_y);
        _mm_storeu_ps(oz.data(), out_z);
    }

    // Four-lane split-sum DFG fit matching pbr::integrate_brdf_approx
    // exactly: saturate (clamp) inputs, linear head, one scalar exp2 per
    // lane (same libm call on the same input bits, so identical results),
    // then the min/max tail in the same order. SSE2-only.
    inline void brdf_dfg4(
        const std::array<float, 4>& view_dot,
        const std::array<float, 4>& roughness,
        std::array<float, 4>& dfg_x,
        std::array<float, 4>& dfg_y
    ) noexcept {
        const __m128 zero = _mm_setzero_ps();
        const __m128 one = _mm_set1_ps(1.0F);
        const auto saturate = [&](__m128 value) noexcept {
            return _mm_min_ps(_mm_max_ps(value, zero), one);
        };

        const __m128 nv = saturate(_mm_loadu_ps(view_dot.data()));
        const __m128 rough = saturate(_mm_loadu_ps(roughness.data()));
        const __m128 r_x = _mm_sub_ps(one, rough);

        const __m128 r_y =
            _mm_sub_ps(_mm_set1_ps(0.0425F), _mm_mul_ps(_mm_set1_ps(0.0275F), rough));
        const __m128 r_z = _mm_sub_ps(_mm_set1_ps(1.04F), _mm_mul_ps(_mm_set1_ps(0.572F), rough));
        const __m128 r_w = _mm_add_ps(_mm_set1_ps(-0.04F), _mm_mul_ps(_mm_set1_ps(0.022F), rough));

        std::array<float, 4> exponent{};
        _mm_storeu_ps(exponent.data(), _mm_mul_ps(_mm_set1_ps(-9.28F), nv));
        std::array<float, 4> fitted{};
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            fitted[lane] = std::exp2(exponent[lane]);
        }

        const __m128 exp_fit = _mm_loadu_ps(fitted.data());
        const __m128 r_x_sq = _mm_mul_ps(r_x, r_x);
        const __m128 a004 = _mm_add_ps(_mm_mul_ps(_mm_min_ps(r_x_sq, exp_fit), r_x), r_y);
        _mm_storeu_ps(
            dfg_x.data(),
            _mm_max_ps(_mm_add_ps(_mm_mul_ps(_mm_set1_ps(-1.04F), a004), r_z), zero)
        );
        _mm_storeu_ps(
            dfg_y.data(),
            _mm_max_ps(_mm_add_ps(_mm_mul_ps(_mm_set1_ps(1.04F), a004), r_w), zero)
        );
    }

    // Non-temporal 32-bit fill for write-once framebuffer planes: sequential
    // movnti stores bypass the cache (no prior fetch) and combine into full
    // lines in the store buffer, halving clear bandwidth. Any 4-byte alignment
    // works; the fence drains before raster threads read the plane.
    inline void stream_fill_u32(std::span<std::uint32_t> out, std::uint32_t value) noexcept {
        const int pattern = static_cast<int>(value);
        // NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast)
        auto* destination = reinterpret_cast<int*>(out.data());
        for (std::size_t index = 0; index < out.size(); ++index) {
            _mm_stream_si32(destination + index, pattern);
        }
        _mm_sfence();
    }

    // Four-lane pack of byte-range channel blends, matching pack_channels
    // exactly: round half up per channel, keep the low 8 bits, pack 0xFFRGB.
    inline void pack_channels4(
        const std::array<float, 4>& c0,
        const std::array<float, 4>& c1,
        const std::array<float, 4>& c2,
        std::array<std::uint32_t, 4>& out
    ) noexcept {
        const __m128 half = _mm_set1_ps(0.5F);
        const __m128i mask = _mm_set1_epi32(0xFF);
        const auto quantize = [&](__m128 value) noexcept {
            return _mm_and_si128(_mm_cvttps_epi32(_mm_add_ps(value, half)), mask);
        };

        __m128i packed = _mm_or_si128(
            _mm_or_si128(
                quantize(_mm_loadu_ps(c0.data())),
                _mm_slli_epi32(quantize(_mm_loadu_ps(c1.data())), 8)
            ),
            _mm_or_si128(
                _mm_slli_epi32(quantize(_mm_loadu_ps(c2.data())), 16),
                _mm_set1_epi32(static_cast<int>(0xFF000000U))
            )
        );

        static_assert(sizeof(packed) == 4U * sizeof(std::uint32_t));
        std::memcpy(out.data(), &packed, sizeof(packed));
    }

    // Four-lane ambient + Lambertian diffuse, matching FloorShader::shade_lit
    // exactly: normalize via sqrt + per-component divide (zero stays zero),
    // max against +0, gain, then per-channel multiply — same operation order.
    inline void apply_light4(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        float sun_x,
        float sun_y,
        float sun_z,
        float ambient,
        const std::array<float, 4>& sun_scale,
        std::array<float, 4>& out_red,
        std::array<float, 4>& out_green,
        std::array<float, 4>& out_blue
    ) noexcept {
        const __m128 zero = _mm_setzero_ps();
        const __m128 vx = _mm_loadu_ps(nx.data());
        const __m128 vy = _mm_loadu_ps(ny.data());
        const __m128 vz = _mm_loadu_ps(nz.data());
        const __m128 dot_nn =
            _mm_add_ps(_mm_add_ps(_mm_mul_ps(vx, vx), _mm_mul_ps(vy, vy)), _mm_mul_ps(vz, vz));

        const __m128 len = _mm_sqrt_ps(dot_nn);
        const __m128 nonzero = _mm_cmpneq_ps(len, zero);
        // Masked divide: zero lanes yield exactly +0, matching the scalar
        // zero-vector branch; nonzero lanes keep the quotient untouched.
        const __m128 hx = _mm_and_ps(_mm_div_ps(vx, len), nonzero);
        const __m128 hy = _mm_and_ps(_mm_div_ps(vy, len), nonzero);
        const __m128 hz = _mm_and_ps(_mm_div_ps(vz, len), nonzero);
        const __m128 diffuse = _mm_max_ps(
            _mm_add_ps(
                _mm_add_ps(_mm_mul_ps(hx, _mm_set1_ps(sun_x)), _mm_mul_ps(hy, _mm_set1_ps(sun_y))),
                _mm_mul_ps(hz, _mm_set1_ps(sun_z))
            ),
            zero
        );

        const __m128 gain =
            _mm_add_ps(_mm_set1_ps(ambient), _mm_mul_ps(diffuse, _mm_loadu_ps(sun_scale.data())));
        _mm_storeu_ps(out_red.data(), _mm_mul_ps(_mm_loadu_ps(red.data()), gain));
        _mm_storeu_ps(out_green.data(), _mm_mul_ps(_mm_loadu_ps(green.data()), gain));
        _mm_storeu_ps(out_blue.data(), _mm_mul_ps(_mm_loadu_ps(blue.data()), gain));
    }

    // Gain + multiply tail of apply_light4 for precomputed
    // dot(normalize(n), sun) lanes (scalar dot, same add/mul order as the
    // packed path, so per-lane bits match): max, gain, per-channel multiply.
    // Lets the quad shader normalize once per lane and share the dot between
    // the shadow slope and the diffuse term instead of normalizing twice.
    inline void apply_light_dot(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        const std::array<float, 4>& dot,
        float ambient,
        const std::array<float, 4>& sun_scale,
        std::array<float, 4>& out_red,
        std::array<float, 4>& out_green,
        std::array<float, 4>& out_blue
    ) noexcept {
        const __m128 zero = _mm_setzero_ps();
        const __m128 diffuse = _mm_max_ps(_mm_loadu_ps(dot.data()), zero);
        const __m128 gain =
            _mm_add_ps(_mm_set1_ps(ambient), _mm_mul_ps(diffuse, _mm_loadu_ps(sun_scale.data())));

        _mm_storeu_ps(out_red.data(), _mm_mul_ps(_mm_loadu_ps(red.data()), gain));
        _mm_storeu_ps(out_green.data(), _mm_mul_ps(_mm_loadu_ps(green.data()), gain));
        _mm_storeu_ps(out_blue.data(), _mm_mul_ps(_mm_loadu_ps(blue.data()), gain));
    }
#else
    // Non-x86_64 fallback with identical semantics.
    inline void barycentric_weights8(
        const std::array<float, 8>& edge1,
        const std::array<float, 8>& edge2,
        float inv_area,
        std::array<float, 8>& l0,
        std::array<float, 8>& l1,
        std::array<float, 8>& l2
    ) noexcept {
        for (std::size_t lane = 0; lane < 8U; ++lane) {
            const auto w0 = edge1[lane] * inv_area;
            const auto w1 = edge2[lane] * inv_area;
            l0[lane] = w0;
            l1[lane] = w1;
            l2[lane] = 1.0F - (w0 + w1);
        }
    }

    inline void quantize_pack8(
        const std::array<float, 8>& red,
        const std::array<float, 8>& green,
        const std::array<float, 8>& blue,
        std::array<std::uint32_t, 8>& out
    ) noexcept {
        for (std::size_t lane = 0; lane < 8U; ++lane) {
            const auto clamp = [](float channel) noexcept {
                return std::clamp(channel, 0.0F, 1.0F);
            };
            const auto pack = [](float channel) noexcept {
                // NOLINTNEXTLINE(bugprone-incorrect-roundings): non-negative bounded domain is exact.
                return static_cast<std::uint32_t>(channel + 0.5F);
            };
            out[lane] = 0xFF000000U
                | (pack(clamp(red[lane]) * 255.0F) << 16U)
                | (pack(clamp(green[lane]) * 255.0F) << 8U)
                | pack(clamp(blue[lane]) * 255.0F);
        }
    }

    inline void quantize_pack4(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        std::array<std::uint32_t, 4>& out
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            const auto clamp = [](float channel) noexcept {
                return std::clamp(channel, 0.0F, 1.0F);
            };
            const auto pack = [](float channel) noexcept {
                // NOLINTNEXTLINE(bugprone-incorrect-roundings): non-negative bounded domain is exact.
                return static_cast<std::uint32_t>(channel + 0.5F);
            };
            out[lane] = 0xFF000000U
                | (pack(clamp(red[lane]) * 255.0F) << 16U)
                | (pack(clamp(green[lane]) * 255.0F) << 8U)
                | pack(clamp(blue[lane]) * 255.0F);
        }
    }

    inline void bilinear_blend4(
        const std::array<float, 4>& v00,
        const std::array<float, 4>& v10,
        const std::array<float, 4>& v01,
        const std::array<float, 4>& v11,
        const std::array<float, 4>& fx,
        const std::array<float, 4>& fy,
        std::array<float, 4>& out
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            const auto wx0 = 1.0F - fx[lane];
            const auto wy0 = 1.0F - fy[lane];
            out[lane] = (v00[lane] * wx0 + v10[lane] * fx[lane])
                * wy0
                + (v01[lane] * wx0 + v11[lane] * fx[lane])
                * fy[lane];
        }
    }

    inline void trilinear_mix4(
        const std::array<float, 4>& low,
        const std::array<float, 4>& high,
        float fraction,
        std::array<float, 4>& out
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            out[lane] = low[lane] + (high[lane] - low[lane]) * fraction;
        }
    }

    inline void reflection4(
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        const std::array<float, 4>& vdx,
        const std::array<float, 4>& vdy,
        const std::array<float, 4>& vdz,
        const std::array<float, 4>& view_dot,
        std::array<float, 4>& rnx,
        std::array<float, 4>& rny,
        std::array<float, 4>& rnz
    ) noexcept {
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            const auto twice = 2.0F * view_dot[lane];
            rnx[lane] = nx[lane] * twice - vdx[lane];
            rny[lane] = ny[lane] * twice - vdy[lane];
            rnz[lane] = nz[lane] * twice - vdz[lane];
        }
    }

    inline void octahedral_encode4(
        const std::array<float, 4>& dx,
        const std::array<float, 4>& dy,
        const std::array<float, 4>& dz,
        std::array<float, 4>& out_u,
        std::array<float, 4>& out_v
    ) noexcept {
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            const auto extent = std::fabs(dx[lane]) + std::fabs(dy[lane]) + std::fabs(dz[lane]);
            const auto scale = extent > 0.0F ? 1.0F / extent : 0.0F;
            const auto folded_x = dx[lane] * scale;
            const auto folded_y = dy[lane] * scale;
            const auto folded_z = dz[lane] * scale;
            const auto sign_x = folded_x < 0.0F ? -1.0F : 1.0F;
            const auto sign_y = folded_y < 0.0F ? -1.0F : 1.0F;
            if (folded_z >= 0.0F) {
                out_u[lane] = folded_x * 0.5F + 0.5F;
                out_v[lane] = folded_y * 0.5F + 0.5F;
            } else {
                out_u[lane] = (1.0F - std::fabs(folded_y)) * sign_x * 0.5F + 0.5F;
                out_v[lane] = (1.0F - std::fabs(folded_x)) * sign_y * 0.5F + 0.5F;
            }
        }
    }

    inline void perturb_normals4(
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        const std::array<float, 4>& tx,
        const std::array<float, 4>& ty,
        const std::array<float, 4>& tz,
        const std::array<float, 4>& tw,
        const std::array<float, 4>& mx,
        const std::array<float, 4>& my,
        const std::array<float, 4>& mz,
        std::array<float, 4>& ox,
        std::array<float, 4>& oy,
        std::array<float, 4>& oz
    ) noexcept {
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            const auto len_axis =
                std::sqrt(tx[lane] * tx[lane] + ty[lane] * ty[lane] + tz[lane] * tz[lane]);
            const auto ax = len_axis == 0.0F ? 0.0F : tx[lane] / len_axis;
            const auto ay = len_axis == 0.0F ? 0.0F : ty[lane] / len_axis;
            const auto az = len_axis == 0.0F ? 0.0F : tz[lane] / len_axis;
            const auto bx = (ny[lane] * az - nz[lane] * ay) * tw[lane];
            const auto by = (nz[lane] * ax - nx[lane] * az) * tw[lane];
            const auto bz = (nx[lane] * ay - ny[lane] * ax) * tw[lane];
            const auto cx = ax * mx[lane] + bx * my[lane] + nx[lane] * mz[lane];
            const auto cy = ay * mx[lane] + by * my[lane] + ny[lane] * mz[lane];
            const auto cz = az * mx[lane] + bz * my[lane] + nz[lane] * mz[lane];
            const auto len_out = std::sqrt(cx * cx + cy * cy + cz * cz);
            ox[lane] = len_out == 0.0F ? 0.0F : cx / len_out;
            oy[lane] = len_out == 0.0F ? 0.0F : cy / len_out;
            oz[lane] = len_out == 0.0F ? 0.0F : cz / len_out;
        }
    }

    inline void brdf_dfg4(
        const std::array<float, 4>& view_dot,
        const std::array<float, 4>& roughness,
        std::array<float, 4>& dfg_x,
        std::array<float, 4>& dfg_y
    ) noexcept {
        for (std::size_t lane = 0U; lane < 4U; ++lane) {
            const auto nv = std::clamp(view_dot[lane], 0.0F, 1.0F);
            const auto rough = std::clamp(roughness[lane], 0.0F, 1.0F);
            const auto r_x = 1.0F - rough;
            const auto r_y = 0.0425F - 0.0275F * rough;
            const auto r_z = 1.04F - 0.572F * rough;
            const auto r_w = -0.04F + 0.022F * rough;
            const auto a004 = std::min(r_x * r_x, std::exp2(-9.28F * nv)) * r_x + r_y;
            dfg_x[lane] = std::max(-1.04F * a004 + r_z, 0.0F);
            dfg_y[lane] = std::max(1.04F * a004 + r_w, 0.0F);
        }
    }

    inline void pack_channels4(
        const std::array<float, 4>& c0,
        const std::array<float, 4>& c1,
        const std::array<float, 4>& c2,
        std::array<std::uint32_t, 4>& out
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            const auto pack = [](float channel) noexcept {
                // NOLINTNEXTLINE(bugprone-incorrect-roundings): non-negative bounded domain is exact.
                return static_cast<std::uint32_t>(channel + 0.5F) & 0xFFU;
            };
            out[lane] =
                0xFF000000U | pack(c0[lane]) | (pack(c1[lane]) << 8U) | (pack(c2[lane]) << 16U);
        }
    }

    inline void stream_fill_u32(std::span<std::uint32_t> out, std::uint32_t value) noexcept {
        for (auto& element : out) {
            element = value;
        }
    }

    inline void apply_light4(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        const std::array<float, 4>& nx,
        const std::array<float, 4>& ny,
        const std::array<float, 4>& nz,
        float sun_x,
        float sun_y,
        float sun_z,
        float ambient,
        const std::array<float, 4>& sun_scale,
        std::array<float, 4>& out_red,
        std::array<float, 4>& out_green,
        std::array<float, 4>& out_blue
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            const auto dot_nn = nx[lane] * nx[lane] + ny[lane] * ny[lane] + nz[lane] * nz[lane];
            const auto len = std::sqrt(dot_nn);
            const auto hx = len == 0.0F ? 0.0F : nx[lane] / len;
            const auto hy = len == 0.0F ? 0.0F : ny[lane] / len;
            const auto hz = len == 0.0F ? 0.0F : nz[lane] / len;
            const auto diffuse = std::max(hx * sun_x + hy * sun_y + hz * sun_z, 0.0F);
            const auto gain = ambient + diffuse * sun_scale[lane];

            out_red[lane] = red[lane] * gain;
            out_green[lane] = green[lane] * gain;
            out_blue[lane] = blue[lane] * gain;
        }
    }

    inline void apply_light_dot(
        const std::array<float, 4>& red,
        const std::array<float, 4>& green,
        const std::array<float, 4>& blue,
        const std::array<float, 4>& dot,
        float ambient,
        const std::array<float, 4>& sun_scale,
        std::array<float, 4>& out_red,
        std::array<float, 4>& out_green,
        std::array<float, 4>& out_blue
    ) noexcept {
        for (std::size_t lane = 0; lane < 4U; ++lane) {
            const auto diffuse = std::max(dot[lane], 0.0F);
            const auto gain = ambient + diffuse * sun_scale[lane];
            out_red[lane] = red[lane] * gain;
            out_green[lane] = green[lane] * gain;
            out_blue[lane] = blue[lane] * gain;
        }
    }
#endif
} // namespace raster::simd
