package wide

import "core:math"
import "core:simd"
import "core:testing"
import "src:pbr"
import "src:vmath"

@(private = "file")
vec4 :: proc(x, y, z, w: f32) -> simd.f32x4 {
	return {x, y, z, w}
}

@(private = "file")
expect_vec4 :: proc(t: ^testing.T, got, want: simd.f32x4, what: string) {
	g := simd.to_array(got)
	w := simd.to_array(want)
	for lane in 0 ..< 4 {
		testing.expectf(
			t,
			g[lane] == w[lane],
			"%s lane %d: got %v want %v",
			what,
			lane,
			g[lane],
			w[lane],
		)
	}
}

@(test)
test_perturb_matches_scalar :: proc(t: ^testing.T) {
	n := [4]vmath.Vec3{{0, 0, 1}, {0, 0.6, 0.8}, {1, 0, 0}, {0, 0, 0}}
	axis := [4]vmath.Vec3{{1, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 0}}
	w := [4]f32{1, 1, -1, 1}
	m := [4]vmath.Vec3{{0, 0, 1}, {0.5, -0.5, 0.5}, {0, 0, 1}, {0, 0, 0}}
	nx := vec4(n[0].x, n[1].x, n[2].x, n[3].x)
	ny := vec4(n[0].y, n[1].y, n[2].y, n[3].y)
	nz := vec4(n[0].z, n[1].z, n[2].z, n[3].z)
	tx := vec4(axis[0].x, axis[1].x, axis[2].x, axis[3].x)
	ty := vec4(axis[0].y, axis[1].y, axis[2].y, axis[3].y)
	tz := vec4(axis[0].z, axis[1].z, axis[2].z, axis[3].z)
	tw := simd.from_array(w)
	mx := vec4(m[0].x, m[1].x, m[2].x, m[3].x)
	my := vec4(m[0].y, m[1].y, m[2].y, m[3].y)
	mz := vec4(m[0].z, m[1].z, m[2].z, m[3].z)
	ox, oy, oz := perturb_normals(nx, ny, nz, tx, ty, tz, tw, mx, my, mz)

	for lane in 0 ..< 4 {
		a := vmath.normalize(axis[lane])
		b := vmath.cross(n[lane], a) * w[lane]
		c := vmath.Vec3 {
			a.x * m[lane].x + b.x * m[lane].y + n[lane].x * m[lane].z,
			a.y * m[lane].x + b.y * m[lane].y + n[lane].y * m[lane].z,
			a.z * m[lane].x + b.z * m[lane].y + n[lane].z * m[lane].z,
		}
		want := vmath.normalize(c)
		gx := simd.to_array(ox)
		gy := simd.to_array(oy)
		gz := simd.to_array(oz)
		testing.expectf(
			t,
			gx[lane] == want.x && gy[lane] == want.y && gz[lane] == want.z,
			"perturb lane %d",
			lane,
		)
	}
}

@(test)
test_reflection_matches_scalar :: proc(t: ^testing.T) {
	n := [4]vmath.Vec3{{0, 0, 1}, {0, 0.6, 0.8}, {1, 0, 0}, {0.3, -0.4, 0.5}}
	d := [4]vmath.Vec3{{0, 0, -1}, {0.1, 0.2, -0.9}, {-1, 0, 0}, {0, 0, 1}}
	nx := vec4(n[0].x, n[1].x, n[2].x, n[3].x)
	ny := vec4(n[0].y, n[1].y, n[2].y, n[3].y)
	nz := vec4(n[0].z, n[1].z, n[2].z, n[3].z)
	dx := vec4(d[0].x, d[1].x, d[2].x, d[3].x)
	dy := vec4(d[0].y, d[1].y, d[2].y, d[3].y)
	dz := vec4(d[0].z, d[1].z, d[2].z, d[3].z)
	vd := vec4(
		vmath.dot(n[0], d[0]),
		vmath.dot(n[1], d[1]),
		vmath.dot(n[2], d[2]),
		vmath.dot(n[3], d[3]),
	)
	rnx, rny, rnz := reflection(nx, ny, nz, dx, dy, dz, vd)
	grx := simd.to_array(rnx)
	gry := simd.to_array(rny)
	grz := simd.to_array(rnz)
	for lane in 0 ..< 4 {
		twice := 2 * vmath.dot(n[lane], d[lane])
		testing.expect_value(t, grx[lane], n[lane].x * twice - d[lane].x)
		testing.expect_value(t, gry[lane], n[lane].y * twice - d[lane].y)
		testing.expect_value(t, grz[lane], n[lane].z * twice - d[lane].z)
	}

}

@(test)
test_octahedral_matches_scalar_in_every_octant :: proc(t: ^testing.T) {
	directions := [12]vmath.Vec3 {
		{0.6, 0.2, 0.2},
		{-0.6, 0.2, 0.2},
		{0.2, -0.6, 0.2},
		{-0.2, -0.6, 0.2},
		{0.6, 0.2, -0.2},
		{-0.6, 0.2, -0.2},
		{0.2, -0.6, -0.2},
		{-0.2, -0.6, -0.2},
		{0, 0, -1},
		{0, 0, 0},
		{1, 0, 0},
		{0, -1, 0},
	}
	for first := 0; first < len(directions); first += 4 {
		d := directions[first:][:4]
		u, v := octahedral_encode(
			vec4(d[0].x, d[1].x, d[2].x, d[3].x),
			vec4(d[0].y, d[1].y, d[2].y, d[3].y),
			vec4(d[0].z, d[1].z, d[2].z, d[3].z),
		)
		got_u, got_v := simd.to_array(u), simd.to_array(v)
		for lane in 0 ..< 4 {
			want := vmath.octahedral_encode(d[lane])
			testing.expectf(
				t,
				got_u[lane] == want.x && got_v[lane] == want.y,
				"%v: %v %v, not %v",
				d[lane],
				got_u[lane],
				got_v[lane],
				want,
			)
		}
	}
}

@(test)
test_dfg_matches_scalar_fit :: proc(t: ^testing.T) {
	// The outer lanes are out of range and clamp like the scalar fit.
	vd := vec4(-0.5, 0.25, 0.7, 1.5)
	rough := vec4(-1, 0.3, 0.65, 2)
	gx, gy := brdf_dfg(vd, rough)
	agx := simd.to_array(gx)
	agy := simd.to_array(gy)
	avd := simd.to_array(vd)
	ar := simd.to_array(rough)
	for lane in 0 ..< 4 {
		want := pbr.integrate_brdf_approx(avd[lane], ar[lane])
		testing.expect_value(t, agx[lane], want.x)
		testing.expect_value(t, agy[lane], want.y)
	}
}

@(test)
test_light_and_pack_match_scalar :: proc(t: ^testing.T) {
	red := vec4(0.1, 0.5, 0.0, 1.0)
	green := vec4(0.9, 0.2, 0.7, 0.3)
	blue := vec4(0.4, 0.8, 0.1, 0.6)
	dot := vec4(-0.5, 0.0, 0.25, 1.0)
	sun := vec4(0.6, 0.0, 0.6, 0.6)
	lr, lg, lb := apply_light_dot(red, green, blue, dot, 0.4, sun)
	ar := simd.to_array(red)
	ag := simd.to_array(green)
	ab := simd.to_array(blue)
	ad := simd.to_array(dot)
	as := simd.to_array(sun)
	alr := simd.to_array(lr)
	alg := simd.to_array(lg)
	alb := simd.to_array(lb)
	for lane in 0 ..< 4 {
		diffuse := max(ad[lane], 0)
		gain := 0.4 + diffuse * as[lane]
		testing.expect_value(t, alr[lane], ar[lane] * gain)
		testing.expect_value(t, alg[lane], ag[lane] * gain)
		testing.expect_value(t, alb[lane], ab[lane] * gain)
	}

	expect_quantized(t, lr, lg, lb)
	// Below zero, above one and either side of a rounding step.
	expect_quantized(
		t,
		vec4(-1, 2, 0.5 / 255, 0.49 / 255),
		vec4(1.5, -0.25, 1, 0),
		vec4(100, 1, -100, 0.5),
	)
}

@(private = "file")
expect_quantized :: proc(t: ^testing.T, red, green, blue: simd.f32x4) {
	r, g, b := simd.to_array(red), simd.to_array(green), simd.to_array(blue)
	packed := quantize_pack(red, green, blue)
	for lane in 0 ..< 4 {
		quantize :: proc(value: f32) -> u32 {
			clamped := clamp(value, 0, 1)
			return u32(clamped * 255 + 0.5) & 0xFF
		}
		shift_r := quantize(r[lane]) << 16
		shift_g := quantize(g[lane]) << 8
		shift_b := quantize(b[lane])
		want := 0xFF000000 | shift_r | shift_g | shift_b
		testing.expect_value(t, packed[lane], want)
	}
}

@(test)
test_exp_matches_the_scalar_one :: proc(t: ^testing.T) {
	// Every 4096th float from -0 to -6.5, the range brdf_dfg asks for.
	last := transmute(u32)f32(-6.5)
	for bits := u32(0x8000_0000); bits <= last; bits += 8 * 4096 {
		x: [8]f32
		for &value, lane in x {
			value = transmute(f32)(bits + u32(lane) * 4096)
		}
		eight := simd.to_array(exp(simd.from_array(x)))
		four := simd.to_array(exp(vec4(x[0], x[1], x[2], x[3])))
		for value, lane in x {
			testing.expect_value(t, eight[lane], math.exp(value))
			if lane < 4 {
				testing.expect_value(t, four[lane], eight[lane])
			}
		}
	}
}

@(test)
test_log2_match_the_scalar_logarithm :: proc(t: ^testing.T) {
	differing := 0
	check :: proc(x: simd.f32x4, differing: ^int) {
		got, values := simd.to_array(log2(x)), simd.to_array(x)
		for value, lane in values {
			differing^ += int(got[lane] != math.log2(value))
		}
	}
	// Coarsely over all of 1 to 2^32, then every value around the powers of two and
	// where the reduction changes sides.
	for bits := u32(0x3F800000); bits < 0x4F800000; bits += 4 * 997 {
		check(transmute(simd.f32x4)(simd.u32x4(bits) + simd.u32x4{0, 997, 1994, 2991}), &differing)
	}
	for exponent in u32(0) ..< 32 {
		for middle in ([]u32{0x3F800200, 0x3FB504F3}) {
			for offset in u32(0) ..< 256 {
				first := middle + exponent << 23 - 512 + 4 * offset
				lanes := simd.u32x4(first) + simd.u32x4{0, 1, 2, 3}
				check(transmute(simd.f32x4)lanes, &differing)
			}
		}
	}
	testing.expect_value(t, differing, 0)
}
