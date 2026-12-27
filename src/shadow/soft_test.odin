package shadow

import cm "core:math"
import "core:math/rand"
import "core:simd"
import "core:slice"
import "core:testing"
import "src:vmath"

// Seen along +Z through a view whose clip coordinates are world coordinates,
// except that depth is halved as in a fitted view.
@(private = "file")
test_shadow :: proc(depth: []f32) -> Soft {
	return {
		depth = depth,
		view = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 0.5, 0}, {0, 0, 0.5, 1}},
		texel = 2.0 / SOFT_SIZE,
		size = DEFAULT_SUN_SIZE,
	}
}

@(private = "file")
TOWARD :: vmath.Vec3{0, 0, 1}

@(test)
test_soft_shadow_fades_across_an_edge :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	look :: proc(shadow: ^Soft, texel_x: f32, normal := TOWARD) -> f32 {
		clip := vmath.Vec4{texel_x / (SOFT_SIZE / 2) - 1, 0, 0.5, 1}
		return soft_visibility(shadow, clip, normal, TOWARD)
	}
	testing.expect_value(t, look(&shadow, 200), f32(1))
	testing.expect_value(t, look(&shadow, 200, -TOWARD), f32(0))

	// Something nearer the light covers texels left of 256.
	for &value, i in depth {
		value = 1 if i % SOFT_SIZE < 256 else 0
	}
	testing.expect_value(t, look(&shadow, 251), f32(0))
	testing.expect_value(t, look(&shadow, 256), f32(0.5))
	testing.expect_value(t, look(&shadow, 261), f32(1))
	previous: f32
	for step in 0 ..= 40 {
		visibility := look(&shadow, 251 + f32(step) / 4)
		testing.expect(t, visibility >= previous, "fades in one direction")
		previous = visibility
	}

	slice.fill(depth, 1)
	testing.expect_value(t, look(&shadow, 256), f32(0))
	testing.expect_value(t, look(&shadow, 2), f32(1)) // filter leaves the map
	testing.expect_value(t, look(&shadow, 511), f32(1))
}

// A tilted plane is the only thing in the map: it must not shadow itself.
@(test)
test_soft_shadow_plane_does_not_shadow_itself :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	for tilt in ([][2]f32{{0, 0}, {1, 0}, {0, -2}, {-5, 3}, {7, 7}}) {
		// World z = tilt.x * x + tilt.y * y, up to 82 degrees from the light.
		for &value, i in depth {
			x := (f32(i % SOFT_SIZE) + 0.5) / (SOFT_SIZE / 2) - 1
			y := 1 - (f32(i / SOFT_SIZE) + 0.5) / (SOFT_SIZE / 2)
			value = (tilt.x * x + tilt.y * y) * 0.5 + 0.5
		}
		normal := vmath.normalize(vmath.Vec3{-tilt.x, -tilt.y, 1})
		for i in 0 ..< 200 {
			x := f32(i) / 250 - 0.4
			y := f32(i * 7 % 200) / 250 - 0.4
			clip := vmath.Vec4{x, y, (tilt.x * x + tilt.y * y) * 0.5 + 0.5, 1}
			visibility := soft_visibility(&shadow, clip, normal, TOWARD)
			testing.expectf(
				t,
				visibility > 0.999,
				"tilt %v at (%v, %v): %v",
				tilt,
				x,
				y,
				visibility,
			)
		}
	}
}

// The filter written out texel by texel for one point.
@(private = "file")
reference_visibility :: proc(shadow: ^Soft, clip: vmath.Vec4, normal: vmath.Vec3) -> f32 {
	if normal.z <= 0 {
		return 0
	}
	// Texel position and depth in the axis-aligned view of test_shadow, moved
	// two texels along the normal.
	size := f32(SOFT_SIZE)
	x := (clip.x + 1) * size / 2 + 2 * normal.x
	y := (1 - clip.y) * size / 2 - 2 * normal.y
	z := clip.z + normal.z / size * 2
	if x < 4 || y < 4 || x >= size - 4 || y >= size - 4 {
		return 1
	}
	slope := vmath.Vec2 {
		clamp(-normal.x / normal.z, -4, 4) / size,
		clamp(normal.y / normal.z, -4, 4) / size,
	}
	first := [2]int{int(cm.floor(x + 0.5)) - 4, int(cm.floor(y + 0.5)) - 4}
	front :: proc(shadow: ^Soft, column, row: int, x, y, z: f32, slope: vmath.Vec2) -> f32 {
		offset := vmath.Vec2{f32(column) + 0.5 - x, f32(row) + 0.5 - y}
		receiver := z + 1.5 / SOFT_SIZE + slope.x * offset.x + slope.y * offset.y
		return shadow.depth[row * SOFT_SIZE + column] - receiver
	}

	casters, distance: f32
	for row in first.y ..< first.y + 8 {
		for column in first.x ..< first.x + 8 {
			if away := front(shadow, column, row, x, y, z, slope); away > 0 {
				casters += 1
				distance += away
			}
		}
	}
	if casters == 0 {
		return 1
	}

	radius := clamp(distance / casters * size * shadow.size, 1.25, 4)
	sum, total: f32
	for row in first.y ..< first.y + 8 {
		for column in first.x ..< first.x + 8 {
			offset := vmath.Vec2{f32(column) + 0.5 - x, f32(row) + 0.5 - y}
			weight := max(radius - abs(offset.x), 0) * max(radius - abs(offset.y), 0)
			total += weight
			if front(shadow, column, row, x, y, z, slope) <= 0 {
				sum += weight
			}
		}
	}
	return sum / total
}

// The closer the caster, the sharper the edge of its shadow.
@(test)
test_soft_shadow_edges_widen_with_the_distance :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	widths: [3]f32
	distances := [3]f32{5, 60, 200}
	for &width, i in widths {
		away := distances[i] / SOFT_SIZE
		for &value, k in depth {
			value = 0.3 + away if k % SOFT_SIZE < 256 else 0
		}
		for step in 0 ..< 200 {
			x := 250 + f32(step) * 0.06
			lit := soft_visibility(&shadow, {x / 256 - 1, 0, 0.3, 1}, TOWARD, TOWARD)
			width += 0.06 if lit > 0 && lit < 1 else 0
		}
	}
	testing.expectf(t, widths[0] < 2 && widths[1] > 3 && widths[2] > 6, "widths %v", widths)
}

// Where nothing is above the point, however it sits between the texels.
@(test)
test_soft_shadow_fully_lit_is_exactly_one :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	short := 0
	for i in 0 ..< 1000 {
		clip := vmath.Vec4{f32(i) * 0.000731, f32(i) * -0.000517, 0.5, 1}
		short += 1 if soft_visibility(&shadow, clip, TOWARD, TOWARD) != 1 else 0
	}
	testing.expect_value(t, short, 0)
}

// Unrelated points in one quad each get the visibility they would get alone.
@(test)
test_soft_shadow_quad_matches_the_filter_written_out :: proc(t: ^testing.T) {
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	for &value in depth {
		value = rand.float32()
	}
	shadow := test_shadow(depth)
	partial := 0
	for _ in 0 ..< 3000 {
		clips: [4]vmath.Vec4
		normals: [4]vmath.Vec3
		light: [4][4]f32
		lanes: [3][4]f32
		wanted := u32(rand.int_max(16))
		for lane in 0 ..< 4 {
			clips[lane] = {
				rand.float32_range(-1.05, 1.05),
				rand.float32_range(-1.05, 1.05),
				rand.float32_range(-0.1, 1.1),
				1,
			}
			for value, c in clips[lane] {
				light[c][lane] = value
			}
			// Some face away, some are nearly edge-on.
			normal := vmath.normalize(
				vmath.Vec3 {
					rand.float32_range(-1, 1),
					rand.float32_range(-1, 1),
					rand.float32_range(-0.2, 1),
				},
			)
			normals[lane] = normal
			lanes.x[lane], lanes.y[lane], lanes.z[lane] = normal.x, normal.y, normal.z
		}
		got := soft_visibility_lanes(
			&shadow,
			transmute([4]simd.f32x4)light,
			{simd.from_array(lanes.x), simd.from_array(lanes.y), simd.from_array(lanes.z)},
			TOWARD,
			wanted,
		)
		for lane in 0 ..< 4 {
			expected: f32
			if wanted & (1 << uint(lane)) != 0 {
				expected = reference_visibility(&shadow, clips[lane], normals[lane])
			}
			partial += 1 if expected > 0 && expected < 1 else 0
			testing.expectf(
				t,
				cm.abs(got[lane] - expected) < 0.002,
				"lane %d of %v at %v facing %v: %v, not %v",
				lane,
				wanted,
				clips[lane],
				normals[lane],
				got[lane],
				expected,
			)
		}
	}
	testing.expect(t, partial > 2000, "most lookups are partly shadowed")
}

// Skipping the filter for points their block shows to be lit must not change
// any result. Receivers lie close to the surface, where a wrong answer shows.
@(test)
test_soft_shadow_blocks_do_not_change_the_filter :: proc(t: ^testing.T) {
	state := rand.create(13)
	context.random_generator = rand.default_random_generator(&state)
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	blocks := make([]Block, SOFT_BLOCKS * SOFT_BLOCKS)
	defer delete(blocks)
	shadow := test_shadow(depth)
	differing, lit, shaded := 0, 0, 0
	for _ in 0 ..< 8 {
		// A tilted plane with rough patches, spikes and holes.
		slope := vmath.Vec2 {
			rand.float32_range(-1, 1) / SOFT_SIZE,
			rand.float32_range(-1, 1) / SOFT_SIZE,
		}
		surface :: proc(slope: vmath.Vec2, x, y: f32) -> f32 {
			return 0.5 + slope.x * (x - 256) + slope.y * (y - 256)
		}
		for &value, i in depth {
			x, y := i % SOFT_SIZE, i / SOFT_SIZE
			value = surface(slope, f32(x) + 0.5, f32(y) + 0.5)
			pick := rand.float32()
			if pick < 0.002 {
				value += rand.float32_range(0, 0.05)
			} else if pick < 0.004 {
				value = 0
			} else if (x / 40 + y / 40) % 4 == 0 {
				value += rand.float32_range(-0.004, 0.004)
			}
		}
		for row in 0 ..< SOFT_BLOCKS {
			shadow.blocks = blocks
			update_blocks(&shadow, row)
		}

		for _ in 0 ..< 4000 {
			light: [4][8]f32
			normals: [3][8]f32
			corner := vmath.Vec2{rand.float32_range(-1, 1), rand.float32_range(-1, 1)}
			for lane in 0 ..< 8 {
				clip := corner + {rand.float32(), rand.float32()} * 0.02
				x := (clip.x + 1) * SOFT_SIZE / 2
				y := (1 - clip.y) * SOFT_SIZE / 2
				normal := vmath.normalize(
					vmath.Vec3{rand.float32_range(-0.6, 0.6), rand.float32_range(-0.6, 0.6), 1},
				)
				light[0][lane], light[1][lane] = clip.x, clip.y
				light[2][lane] = surface(slope, x, y) + rand.float32_range(-0.008, 0.012)
				light[3][lane] = 1
				normals[0][lane], normals[1][lane], normals[2][lane] = normal.x, normal.y, normal.z
			}
			wanted := u32(rand.int_max(256))
			clips := transmute([4]#simd[8]f32)light
			facing := transmute([3]#simd[8]f32)normals
			bare := shadow
			bare.blocks = nil
			want := soft_visibility_lanes(&bare, clips, facing, TOWARD, wanted)
			got := soft_visibility_lanes(&shadow, clips, facing, TOWARD, wanted)
			differing += 1 if got != want else 0
			for value in want {
				lit += 1 if value == 1 else 0
				shaded += 1 if value > 0 && value < 1 else 0
			}
		}
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, lit > 1000 && shaded > 1000, "both outcomes occur")
}

@(test)
test_soft_shadow_edge_on_and_outside_points :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	slice.fill(depth, 1)
	// A surface edge-on to the sun gets none of it.
	testing.expect_value(t, soft_visibility(&shadow, {0, 0, 2, 1}, {0.6, 0.8, 0}, TOWARD), f32(0))
	// Points the map does not reach are lit.
	outside := []vmath.Vec4 {
		{-3, 0, 0.5, 1},
		{3, 0, 0.5, 1},
		{0, -3, 0.5, 1},
		{0, 3, 0.5, 1},
		{cm.nan_f32(), 0, 0.5, 1},
	}
	for clip in outside {
		got := soft_visibility(&shadow, clip, TOWARD, TOWARD)
		testing.expectf(t, got == 1, "%v: %v", clip, got)
	}
}

@(test)
test_soft_shadow_eight_lanes_match_single_lookups :: proc(t: ^testing.T) {
	state := rand.create(5)
	context.random_generator = rand.default_random_generator(&state)
	depth := make([]f32, SOFT_SIZE * SOFT_SIZE)
	defer delete(depth)
	for &value in depth {
		value = rand.float32()
	}
	shadow := test_shadow(depth)
	differing := 0
	for _ in 0 ..< 500 {
		clips: [8]vmath.Vec4
		light: [4][8]f32
		normals: [3][8]f32
		for lane in 0 ..< 8 {
			clips[lane] = {
				rand.float32_range(-1.05, 1.05),
				rand.float32_range(-1.05, 1.05),
				rand.float32(),
				1,
			}
			for value, c in clips[lane] {
				light[c][lane] = value
			}
			normals[2][lane] = 1
		}
		wanted := u32(rand.int_max(256))
		got := soft_visibility_lanes(
			&shadow,
			transmute([4]#simd[8]f32)light,
			transmute([3]#simd[8]f32)normals,
			TOWARD,
			wanted,
		)
		for lane in 0 ..< 8 {
			expected: f32
			if wanted & (1 << uint(lane)) != 0 {
				expected = soft_visibility(&shadow, clips[lane], TOWARD, TOWARD)
			}
			differing += 1 if got[lane] != expected else 0
		}
	}
	testing.expect_value(t, differing, 0)
}

// Reverse-Z: a cleared map is at the far plane everywhere.
@(test)
test_clear_map_removes_every_caster :: proc(t: ^testing.T) {
	shadow := init()
	defer destroy(&shadow)
	testing.expect_value(t, len(shadow.depth), MAP_SIZE * MAP_SIZE)
	slice.fill(shadow.depth, 0.5)
	clear_map(&shadow)
	left := 0
	for value in shadow.depth {
		left += 1 if value != 0 else 0
	}
	testing.expect_value(t, left, 0)
}
