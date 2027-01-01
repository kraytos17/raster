package simd_fuzz

import common "../common"
import "core:math"
import "core:simd"
import colors "src:color"
import "src:shade"
import "src:texture"
import "src:vmath"
import "src:wide"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	if len(data) == 0 {
		return
	}

	r := common.reader(data)
	_ = common.next_byte(&r)
	switch data[0] % 4 {
	case 0:
		common.require(shade.fuzz_store_pbr(data[1:]), "SIMD store differs from scalar")
	case 1:
		for _ in 0 ..< 16 {
			x := common.f32_bits(&r)
			common.require(
				colors.encode_byte(x) == colors.quantize(colors.from_linear(x) * 255),
				"encode_byte differs from reference",
			)
		}

		values: [8]f32
		for &value in values {
			value = common.f32_bits(&r)
		}

		packed := simd.to_array(colors.encode_lanes(simd.from_array(values)))
		for value, lane in values {
			want: u32 = 0 if value != value else colors.encode_byte(value)
			common.require(u32(packed[lane]) == want, "encode_lanes differs from encode_byte")
		}
	case 2:
		texture_case(&r)
	case:
		wide_case(&r)
	}
}

texture_case :: proc(r: ^common.Reader) {
	width := common.int_value(r, 1, 16)
	height := common.int_value(r, 1, 16)
	pixels := make([]u32, width * height)
	defer delete(pixels)
	for &pixel in pixels {
		pixel = u32(common.uint_value(r, 4))
	}
	tex, err := texture.init(
		width,
		height,
		pixels,
		texture.Layout(common.int_value(r, 0, 2)),
		texture.Color_Space(common.int_value(r, 0, 1)),
	)

	common.require(err == .None, "texture init")
	defer texture.destroy(&tex)

	tex.wrap_s = texture.Wrap(common.int_value(r, 0, 2))
	tex.wrap_t = texture.Wrap(common.int_value(r, 0, 2))
	tex.min_filter = texture.Min_Filter(common.int_value(r, 0, 5))
	tex.mag_filter = texture.Filter(common.int_value(r, 0, 1))
	tex.anisotropy = f32(common.int_value(r, 1, 16))
	for _ in 0 ..< 8 {
		u := [4]f32{common.f32_bits(r), common.f32_bits(r), common.f32_bits(r), common.f32_bits(r)}
		v := [4]f32{common.f32_bits(r), common.f32_bits(r), common.f32_bits(r), common.f32_bits(r)}
		lod := common.f32_bits(r)
		quad := texture.sample_trilinear_quad4_lod(&tex, u, v, lod)
		rgb := texture.sample_trilinear_rgb_quad4_lod(&tex, u, v, lod)
		for lane in 0 ..< 4 {
			common.require(
				quad[lane] == texture.sample_trilinear(&tex, u[lane], v[lane], lod),
				"quad sampler differs from scalar",
			)

			want := texture.sample_trilinear_rgb(&tex, u[lane], v[lane], lod)
			got_bits := transmute([3]u32)rgb[lane]
			want_bits := transmute([3]u32)want
			common.require(got_bits == want_bits, "quad rgb sampler differs from scalar")
		}
	}
	mixed_case(r, &tex)
}

// Lanes with different derivatives must sample as each set does on its own.
mixed_case :: proc(r: ^common.Reader, tex: ^texture.Texture) {
	derivatives: texture.Lane_Derivatives
	derivatives.count = common.int_value(r, 1, 4)
	for &set in derivatives.sets[:derivatives.count] {
		set.duv_dx = {common.f32_bits(r), common.f32_bits(r)}
		set.duv_dy = {common.f32_bits(r), common.f32_bits(r)}
	}
	for &of in derivatives.of {
		of = common.int_value(r, 0, derivatives.count - 1)
	}

	u := [4]f32{common.f32_bits(r), common.f32_bits(r), common.f32_bits(r), common.f32_bits(r)}
	v := [4]f32{common.f32_bits(r), common.f32_bits(r), common.f32_bits(r), common.f32_bits(r)}
	packed := texture.sample_trilinear_quad4_mixed(tex, u, v, &derivatives, nil)
	rgb := texture.rgb4_lanes(texture.sample_trilinear_rgb4_mixed(tex, u, v, &derivatives, nil))
	for lane in 0 ..< 4 {
		set := derivatives.sets[derivatives.of[lane]]
		common.require(
			packed[lane] == texture.sample_trilinear_quad4(tex, u, v, set)[lane],
			"mixed quad sampler differs from uniform",
		)

		want := texture.sample_trilinear_rgb_quad4(tex, u, v, set)[lane]
		common.require(
			transmute([3]u32)rgb[lane] == transmute([3]u32)want,
			"mixed rgb sampler differs from uniform",
		)
	}
}

wide_case :: proc(r: ^common.Reader) {
	vals := proc(r: ^common.Reader) -> [8]f32 {
		out: [8]f32
		for &value in out {
			value = common.f32_value(r, -2, 2)
		}
		return out
	}

	x := vals(r)
	y := vals(r)
	z := vals(r)
	ox, oy, oz := wide.normalize(simd.from_array(x), simd.from_array(y), simd.from_array(z))
	gx, gy, gz := simd.to_array(ox), simd.to_array(oy), simd.to_array(oz)
	for lane in 0 ..< 8 {
		want := vmath.normalize(vmath.Vec3{x[lane], y[lane], z[lane]})
		common.require(
			gx[lane] == want.x && gy[lane] == want.y && gz[lane] == want.z,
			"normalize differs from scalar",
		)
	}

	e := [8]f32{}
	for &value in e {
		value = common.f32_value(r, -100, 10)
	}

	ge := simd.to_array(wide.exp(simd.from_array(e)))
	for value, lane in e {
		common.require(ge[lane] == math.exp(value), "exp differs from scalar")
	}

	g := [8]f32{}
	for &value in g {
		value = 1 + common.f32_value(r, 0, 1000)
	}

	gl := simd.to_array(wide.log2(simd.from_array(g)))
	for value, lane in g {
		common.require(gl[lane] == math.log2(value), "log2 differs from scalar")
	}

	nx, ny, nz := wide.reflection(
		simd.from_array(x),
		simd.from_array(y),
		simd.from_array(z),
		simd.from_array(x),
		simd.from_array(y),
		simd.from_array(z),
		simd.from_array(x),
	)

	rx, ry, rz := simd.to_array(nx), simd.to_array(ny), simd.to_array(nz)
	for lane in 0 ..< 8 {
		n := vmath.Vec3{x[lane], y[lane], z[lane]}
		common.require(rx[lane] == n.x * (2 * x[lane]) - n.x, "reflection differs")
		common.require(ry[lane] == n.y * (2 * x[lane]) - n.y, "reflection differs")
		common.require(rz[lane] == n.z * (2 * x[lane]) - n.z, "reflection differs")
	}
}
