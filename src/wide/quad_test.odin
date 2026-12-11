package wide

import "core:math"
import simd "core:simd"
import "core:testing"
import "src:pbr"
import "src:vmath"

@(private = "file")
vec4 :: proc(x, y, z, w: f32) -> simd.f32x4 {
	return {x, y, z, w}
}

@(private = "file")
expect_vec4 :: proc(t: ^testing.T, got, want: simd.f32x4, what: string) {
	g := transmute([4]f32)got
	w := transmute([4]f32)want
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
test_bilinear_blend_matches_scalar :: proc(t: ^testing.T) {
	v00 := vec4(0.1, 0.5, 0.0, 1.0)
	v10 := vec4(0.9, 0.2, 0.7, 0.3)
	v01 := vec4(0.4, 0.8, 0.1, 0.6)
	v11 := vec4(0.0, 1.0, 0.5, 0.9)
	fx := vec4(0.0, 0.25, 0.75, 1.0)
	fy := vec4(1.0, 0.5, 0.33, 0.0)
	got := bilinear_blend4(v00, v10, v01, v11, fx, fy)

	a00 := transmute([4]f32)v00
	a10 := transmute([4]f32)v10
	a01 := transmute([4]f32)v01
	a11 := transmute([4]f32)v11
	afx := transmute([4]f32)fx
	afy := transmute([4]f32)fy
	want: [4]f32
	for lane in 0 ..< 4 {
		wx0 := 1 - afx[lane]
		wy0 := 1 - afy[lane]
		top := a00[lane] * wx0 + a10[lane] * afx[lane]
		bottom := a01[lane] * wx0 + a11[lane] * afx[lane]
		want[lane] = top * wy0 + bottom * afy[lane]
	}
	expect_vec4(t, got, transmute(simd.f32x4)want, "blend")
}

@(test)
test_trilinear_mix_matches_scalar :: proc(t: ^testing.T) {
	low := vec4(0.1, 0.5, 0.0, 1.0)
	high := vec4(0.9, 0.2, 0.7, 0.3)
	got := trilinear_mix4(low, high, 0.4)
	a := transmute([4]f32)low
	b := transmute([4]f32)high
	want: [4]f32
	for lane in 0 ..< 4 {
		want[lane] = a[lane] + (b[lane] - a[lane]) * 0.4
	}
	expect_vec4(t, got, transmute(simd.f32x4)want, "mix")
}

@(test)
test_coordinates_match_scalar_wrap :: proc(t: ^testing.T) {
	u := vec4(0.05, 1.31, -0.6, 2.75)
	v := vec4(0.12, -0.3, 0.93, 1.4)
	base_x, base_y, frac_x, frac_y := bilinear_coordinates4(u, v, 64, 32)
	au := transmute([4]f32)u
	av := transmute([4]f32)v
	afx := transmute([4]f32)frac_x
	afy := transmute([4]f32)frac_y
	for lane in 0 ..< 4 {
		wu := au[lane] - math.floor(au[lane])
		wv := av[lane] - math.floor(av[lane])
		tx := wu * 64 - 0.5
		ty := wv * 32 - 0.5
		fx := math.floor(tx)
		fy := math.floor(ty)
		testing.expect_value(t, base_x[lane], i32(fx))
		testing.expect_value(t, base_y[lane], i32(fy))
		testing.expect_value(t, afx[lane], tx - fx)
		testing.expect_value(t, afy[lane], ty - fy)
	}
}

@(test)
test_weights8_match_scalar :: proc(t: ^testing.T) {
	if !cpu_has_avx2() {
		return // mirrors the C++ SUCCEED-and-return gate
	}

	// Mirrors test_simd.cpp: LCG state, E1/E2 in [-1e7, 1e7],
	// inv_area = (k%1000+1)*1e-6, exact == per lane.
	state: u32 = 0x12345678
	next_unit :: proc(state: ^u32) -> f32 {
		state^ = state^ * 1664525 + 1013904223
		return f32(state^ >> 8) / 16777216
	}
	for k in 0 ..< 256 {
		e1, e2: [8]f32
		for lane in 0 ..< 8 {
			e1[lane] = next_unit(&state) * 20000000 - 10000000
			e2[lane] = next_unit(&state) * 20000000 - 10000000
		}
		inv_area := f32(k % 1000 + 1) * 1e-6
		w0, w1, w2 := barycentric_weights8(
			transmute(simd.f32x8)e1,
			transmute(simd.f32x8)e2,
			inv_area,
		)
		a0 := transmute([8]f32)w0
		a1 := transmute([8]f32)w1
		a2 := transmute([8]f32)w2
		for lane in 0 ..< 8 {
			l0 := e1[lane] * inv_area
			l1 := e2[lane] * inv_area
			testing.expect_value(t, a0[lane], l0)
			testing.expect_value(t, a1[lane], l1)
			testing.expect_value(t, a2[lane], 1 - (l0 + l1))
		}
	}
}

@(test)
test_perturb_matches_scalar :: proc(t: ^testing.T) {
	n := [4]vmath.Vec3f{{0, 0, 1}, {0, 0.6, 0.8}, {1, 0, 0}, {0, 0, 0}}
	axis := [4]vmath.Vec3f{{1, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 0}}
	w := [4]f32{1, 1, -1, 1}
	m := [4]vmath.Vec3f{{0, 0, 1}, {0.5, -0.5, 0.5}, {0, 0, 1}, {0, 0, 0}}
	nx := vec4(n[0].x, n[1].x, n[2].x, n[3].x)
	ny := vec4(n[0].y, n[1].y, n[2].y, n[3].y)
	nz := vec4(n[0].z, n[1].z, n[2].z, n[3].z)
	tx := vec4(axis[0].x, axis[1].x, axis[2].x, axis[3].x)
	ty := vec4(axis[0].y, axis[1].y, axis[2].y, axis[3].y)
	tz := vec4(axis[0].z, axis[1].z, axis[2].z, axis[3].z)
	tw := transmute(simd.f32x4)w
	mx := vec4(m[0].x, m[1].x, m[2].x, m[3].x)
	my := vec4(m[0].y, m[1].y, m[2].y, m[3].y)
	mz := vec4(m[0].z, m[1].z, m[2].z, m[3].z)
	ox, oy, oz := perturb_normals4(nx, ny, nz, tx, ty, tz, tw, mx, my, mz)

	for lane in 0 ..< 4 {
		a := vmath.normalize(axis[lane])
		b := vmath.cross(n[lane], a) * w[lane]
		c := vmath.Vec3f {
			a.x * m[lane].x + b.x * m[lane].y + n[lane].x * m[lane].z,
			a.y * m[lane].x + b.y * m[lane].y + n[lane].y * m[lane].z,
			a.z * m[lane].x + b.z * m[lane].y + n[lane].z * m[lane].z,
		}
		want := vmath.normalize(c)
		gx := transmute([4]f32)ox
		gy := transmute([4]f32)oy
		gz := transmute([4]f32)oz
		testing.expectf(
			t,
			gx[lane] == want.x && gy[lane] == want.y && gz[lane] == want.z,
			"perturb lane %d",
			lane,
		)
	}
}

@(test)
test_reflection_and_octahedral_match_scalar :: proc(t: ^testing.T) {
	n := [4]vmath.Vec3f{{0, 0, 1}, {0, 0.6, 0.8}, {1, 0, 0}, {0.3, -0.4, 0.5}}
	d := [4]vmath.Vec3f{{0, 0, -1}, {0.1, 0.2, -0.9}, {-1, 0, 0}, {0, 0, 1}}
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
	rnx, rny, rnz := reflection4(nx, ny, nz, dx, dy, dz, vd)
	grx := transmute([4]f32)rnx
	gry := transmute([4]f32)rny
	grz := transmute([4]f32)rnz
	for lane in 0 ..< 4 {
		twice := 2 * vmath.dot(n[lane], d[lane])
		testing.expect_value(t, grx[lane], n[lane].x * twice - d[lane].x)
		testing.expect_value(t, gry[lane], n[lane].y * twice - d[lane].y)
		testing.expect_value(t, grz[lane], n[lane].z * twice - d[lane].z)
	}

	eu, ev := octahedral_encode4(nx, ny, nz)
	gu := transmute([4]f32)eu
	gv := transmute([4]f32)ev
	for lane in 0 ..< 4 {
		want := pbr.octahedral_encode(n[lane])
		testing.expect_value(t, gu[lane], want.x)
		testing.expect_value(t, gv[lane], want.y)
	}
}

@(test)
test_dfg_matches_scalar_fit :: proc(t: ^testing.T) {
	vd := vec4(0.0, 0.25, 0.7, 1.0)
	rough := vec4(0.0, 0.3, 0.65, 1.0)
	gx, gy := brdf_dfg4(vd, rough)
	agx := transmute([4]f32)gx
	agy := transmute([4]f32)gy
	avd := transmute([4]f32)vd
	ar := transmute([4]f32)rough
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
	lr, lg, lb := apply_light_dot4(red, green, blue, dot, 0.4, sun)
	ar := transmute([4]f32)red
	ag := transmute([4]f32)green
	ab := transmute([4]f32)blue
	ad := transmute([4]f32)dot
	as := transmute([4]f32)sun
	alr := transmute([4]f32)lr
	alg := transmute([4]f32)lg
	alb := transmute([4]f32)lb
	for lane in 0 ..< 4 {
		diffuse := max(ad[lane], 0)
		gain := 0.4 + diffuse * as[lane]
		testing.expect_value(t, alr[lane], ar[lane] * gain)
		testing.expect_value(t, alg[lane], ag[lane] * gain)
		testing.expect_value(t, alb[lane], ab[lane] * gain)
	}

	packed := quantize_pack4(lr, lg, lb)
	for lane in 0 ..< 4 {
		quantize :: proc(value: f32) -> u32 {
			clamped := clamp(value, 0, 1)
			return u32(clamped * 255 + 0.5) & 0xFF
		}
		shift_r := quantize(alr[lane]) << 16
		shift_g := quantize(alg[lane]) << 8
		shift_b := quantize(alb[lane])
		want := 0xFF000000 | shift_r | shift_g | shift_b
		testing.expect_value(t, packed[lane], want)
	}
}
