package environment

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "src:asset"
import "src:logs"
import "src:texture"
import "src:vmath"

// Mip chain of an octahedral direction map, decoded to linear R,G,B,0. Each
// level carries a border of one texel, so filtering needs no wrapping: past an
// edge the map continues at the same edge, mirrored along it.
Map :: struct {
	levels:    []Level,
	texels:    [][4]f32, // every level in turn, row-major
	allocator: runtime.Allocator,
}

Level :: struct {
	width, height: f32, // without the border
	stride, first: i32, // texels per row with the border, and the first texel
}

// One level of linear R,G,B,0 texels, row by row.
Float_Image :: struct {
	width, height: int,
	texels:        [][4]f32,
}

// Room for levels of the given sizes, each with its border.
@(private = "file")
map_make :: proc(sizes: [][2]int, allocator: runtime.Allocator) -> (environment: Map, ok: bool) {
	count := 0
	for size in sizes {
		count += (size.x + 2) * (size.y + 2)
	}

	environment.allocator = allocator
	alloc_err: runtime.Allocator_Error
	environment.levels, alloc_err = make([]Level, len(sizes), allocator)
	if alloc_err == nil {
		environment.texels, alloc_err = make([][4]f32, count, allocator)
	}
	if alloc_err != nil {
		destroy(&environment)
		return {}, false
	}

	first := 0
	for size, i in sizes {
		environment.levels[i] = {f32(size.x), f32(size.y), i32(size.x + 2), i32(first)}
		first += (size.x + 2) * (size.y + 2)
	}
	return environment, true
}

// A map of linear light levels, finest first, which are copied.
init_floats :: proc(
	images: []Float_Image,
	allocator := context.allocator,
) -> (
	environment: Map,
	err: asset.Error,
) {
	sizes := make([][2]int, len(images), context.temp_allocator)
	for image, i in images {
		sizes[i] = {image.width, image.height}
	}

	ok: bool
	environment, ok = map_make(sizes, allocator)
	if !ok {
		return {}, asset.fail(.Environment, .AllocationFailed, "no memory for a light map of %d levels, the finest %dx%d", len(images), images[0].width, images[0].height)
	}

	at := 0
	for image in images {
		for y in -1 ..= image.height {
			for x in -1 ..= image.width {
				column, row := vmath.octahedral_fold(x, y, image.width, image.height)
				environment.texels[at] = image.texels[row * image.width + column]
				at += 1
			}
		}
	}
	return environment, .None
}

// Decodes every level of `tex`, which can be destroyed afterwards.
init :: proc(
	tex: ^texture.Texture,
	allocator := context.allocator,
) -> (
	environment: Map,
	err: texture.Error,
) {
	sizes := make([][2]int, len(tex.levels), context.temp_allocator)
	for level, i in tex.levels {
		sizes[i] = {level.width, level.height}
	}

	ok: bool
	environment, ok = map_make(sizes, allocator)
	if !ok {
		logs.debug(
			.Environment,
			"no memory for a light map of %d levels, the finest %dx%d",
			len(tex.levels),
			tex.levels[0].width,
			tex.levels[0].height,
		)
		return {}, .Out_Of_Memory
	}

	first := 0
	for &level in tex.levels {
		width, height := level.width, level.height
		for y in -1 ..= height {
			for x in -1 ..= width {
				column, row := vmath.octahedral_fold(x, y, width, height)
				texel := texture.texel(
					&level,
					texture.layout_index(level.layout, width, height, row, column),
				)

				color := texture.texel_rgb(texel, tex.color_space)
				environment.texels[first] = {color.x, color.y, color.z, 0}
				first += 1
			}
		}
	}
	return environment, .None
}

destroy :: proc(environment: ^Map) {
	delete(environment.texels, environment.allocator)
	delete(environment.levels, environment.allocator)
	environment.texels, environment.levels = nil, nil
}

// Eight colours: R, G and B vectors in linear light.
Rgb8 :: [3]#simd[8]f32

// Environment_Level of every lane.
@(private = "file")
Levels8 :: struct {
	width, height: simd.f32x8,
	stride, first: simd.i32x8,
}

@(private = "file")
levels8 :: #force_inline proc(environment: ^Map, index: simd.i32x8) -> (levels: Levels8) {
	pair :: #force_inline proc(levels: []Level, a, b: i32) -> simd.f32x8 {
		low, high := transmute(simd.f32x4)levels[a], transmute(simd.f32x4)levels[b]
		return simd.shuffle(low, high, 0, 1, 2, 3, 4, 5, 6, 7)
	}

	// The records of the eight lanes, transposed.
	i := simd.to_array(index)
	r04, r15 := pair(environment.levels, i[0], i[4]), pair(environment.levels, i[1], i[5])
	r26, r37 := pair(environment.levels, i[2], i[6]), pair(environment.levels, i[3], i[7])
	sizes_01 := simd.shuffle(r04, r15, 0, 8, 1, 9, 4, 12, 5, 13)
	sizes_23 := simd.shuffle(r26, r37, 0, 8, 1, 9, 4, 12, 5, 13)
	spans_01 := simd.shuffle(r04, r15, 2, 10, 3, 11, 6, 14, 7, 15)
	spans_23 := simd.shuffle(r26, r37, 2, 10, 3, 11, 6, 14, 7, 15)
	levels.width = simd.shuffle(sizes_01, sizes_23, 0, 1, 8, 9, 4, 5, 12, 13)
	levels.height = simd.shuffle(sizes_01, sizes_23, 2, 3, 10, 11, 6, 7, 14, 15)
	levels.stride = transmute(simd.i32x8)simd.shuffle(spans_01, spans_23, 0, 1, 8, 9, 4, 5, 12, 13)
	levels.first = transmute(simd.i32x8)simd.shuffle(
		spans_01,
		spans_23,
		2,
		3,
		10,
		11,
		6,
		7,
		14,
		15,
	)
	return levels
}

// Pairs of lanes, 0 and 1 first, each repeated over the channels of a texel.
@(private = "file")
spread :: #force_inline proc(x: simd.f32x8) -> [4]simd.f32x8 {
	return {
		simd.shuffle(x, x, 0, 0, 0, 0, 1, 1, 1, 1),
		simd.shuffle(x, x, 2, 2, 2, 2, 3, 3, 3, 3),
		simd.shuffle(x, x, 4, 4, 4, 4, 5, 5, 5, 5),
		simd.shuffle(x, x, 6, 6, 6, 6, 7, 7, 7, 7),
	}
}

// Bilinear lookup at one level per lane. Each result holds the colours of two
// lanes, as stored.
@(private = "file")
environment_bilinear8 :: #force_inline proc(
	environment: ^Map,
	levels: Levels8,
	u, v: simd.f32x8,
) -> (
	colors: [4]simd.f32x8,
) {
	// First texel, counting the border, and blend fraction along one axis. The
	// coordinate is clamped to [0, 1]; NaN becomes 0.
	axis :: #force_inline proc(
		coordinate, extent: simd.f32x8,
	) -> (
		first: simd.i32x8,
		fraction: simd.f32x8,
	) {
		zero, one := simd.f32x8(0), simd.f32x8(1)
		positive := simd.lanes_gt(coordinate, zero)
		clamped := simd.select(positive, simd.min(coordinate, one), zero)
		texel := clamped * extent - simd.f32x8(0.5)
		base :=
			simd.i32x8(texel) -
			simd.select(simd.lanes_lt(texel, zero), simd.i32x8(1), simd.i32x8(0))
		return base + simd.i32x8(1), texel - simd.f32x8(base)
	}

	load2 :: #force_inline proc(a, b: ^[4]f32) -> simd.f32x8 {
		low := intrinsics.unaligned_load((^simd.f32x4)(a))
		high := intrinsics.unaligned_load((^simd.f32x4)(b))
		return simd.shuffle(low, high, 0, 1, 2, 3, 4, 5, 6, 7)
	}

	first_x, fraction_x := axis(u, levels.width)
	first_y, fraction_y := axis(v, levels.height)
	corner := levels.first + first_y * levels.stride + first_x
	// One check for all 32 texels: the last of each lane is a row and a column
	// past its first.
	last := corner + levels.stride + simd.i32x8(1)
	outside :=
		simd.lanes_lt(corner, simd.i32x8(0)) |
		simd.lanes_ge(last, simd.i32x8(i32(len(environment.texels))))

	assert(simd.reduce_or(outside) == 0, "environment lookup outside the map")
	texels := raw_data(environment.texels)
	corners := simd.to_array(corner)
	strides := simd.to_array(levels.stride)
	right, left := spread(fraction_x), spread(1 - fraction_x)
	lower, upper := spread(fraction_y), spread(1 - fraction_y)
	#unroll for pair in 0 ..< 4 {
		a, b := 2 * pair, 2 * pair + 1
		stride_a, stride_b := int(strides[a]), int(strides[b])
		corners_a := texels[corners[a]:]
		corners_b := texels[corners[b]:]
		top :=
			load2(&corners_a[0], &corners_b[0]) * left[pair] +
			load2(&corners_a[1], &corners_b[1]) * right[pair]
		bottom :=
			load2(&corners_a[stride_a], &corners_b[stride_b]) * left[pair] +
			load2(&corners_a[stride_a + 1], &corners_b[stride_b + 1]) * right[pair]
		colors[pair] = top * upper[pair] + bottom * lower[pair]
	}
	return colors
}

// Trilinear lookups at octahedral coordinates (see pbr.octahedral_encode), each
// lane at its own level. Fractions near a level snap to it, as in mip_blend.
sample8 :: proc(environment: ^Map, u, v, lods: #simd[8]f32) -> Rgb8 {
	top := i32(len(environment.levels) - 1)
	lod := simd.clamp(lods, simd.f32x8(0), simd.f32x8(f32(top)))
	low := simd.i32x8(lod)
	high := simd.min(low + simd.i32x8(1), simd.i32x8(top))
	fraction := lod - simd.f32x8(low)
	snap_low := simd.lanes_lt(fraction, simd.f32x8(1.0 / 32))
	snap_high := simd.lanes_gt(fraction, simd.f32x8(31.0 / 32))
	fraction = simd.select(snap_low | snap_high, simd.f32x8(0), fraction)
	high = simd.select(snap_low, low, high)
	low = simd.select(snap_high, high, low)
	colors := environment_bilinear8(environment, levels8(environment, low), u, v)
	if low != high {
		coarser := environment_bilinear8(environment, levels8(environment, high), u, v)
		fractions := spread(fraction)
		#unroll for pair in 0 ..< 4 {
			colors[pair] += (coarser[pair] - colors[pair]) * fractions[pair]
		}
	}
	return environment_rgb8(colors)
}

// Bilinear lookups in the finest level: sample8 with every lod 0.
sample_base8 :: proc(environment: ^Map, u, v: #simd[8]f32) -> Rgb8 {
	finest := environment.levels[0]
	levels := Levels8 {
		width  = simd.f32x8(finest.width),
		height = simd.f32x8(finest.height),
		stride = simd.i32x8(finest.stride),
		first  = simd.i32x8(finest.first),
	}
	return environment_rgb8(environment_bilinear8(environment, levels, u, v))
}

// The colours of environment_bilinear8, one vector per channel.
@(private)
environment_rgb8 :: #force_inline proc(colors: [4]simd.f32x8) -> Rgb8 {
	c04 := simd.shuffle(colors[0], colors[2], 0, 1, 2, 3, 8, 9, 10, 11)
	c15 := simd.shuffle(colors[0], colors[2], 4, 5, 6, 7, 12, 13, 14, 15)
	c26 := simd.shuffle(colors[1], colors[3], 0, 1, 2, 3, 8, 9, 10, 11)
	c37 := simd.shuffle(colors[1], colors[3], 4, 5, 6, 7, 12, 13, 14, 15)
	rg_01 := simd.shuffle(c04, c15, 0, 8, 1, 9, 4, 12, 5, 13)
	rg_23 := simd.shuffle(c26, c37, 0, 8, 1, 9, 4, 12, 5, 13)
	b_01 := simd.shuffle(c04, c15, 2, 10, 3, 11, 6, 14, 7, 15)
	b_23 := simd.shuffle(c26, c37, 2, 10, 3, 11, 6, 14, 7, 15)
	return {
		simd.shuffle(rg_01, rg_23, 0, 1, 8, 9, 4, 5, 12, 13),
		simd.shuffle(rg_01, rg_23, 2, 3, 10, 11, 6, 7, 14, 15),
		simd.shuffle(b_01, b_23, 0, 1, 8, 9, 4, 5, 12, 13),
	}
}

// sample8 for four lanes, with one R,G,B vector per lane.
sample_quad4 :: proc(environment: ^Map, u, v, lods: [4]f32) -> [4]vmath.Vec3 {
	return first_quad(sample8(environment, twice(u), twice(v), twice(lods)))
}

// sample_base8 for four lanes, with one R,G,B vector per lane.
sample_base_quad4 :: proc(environment: ^Map, u, v: [4]f32) -> [4]vmath.Vec3 {
	return first_quad(sample_base8(environment, twice(u), twice(v)))
}

@(private = "file")
twice :: #force_inline proc(x: [4]f32) -> simd.f32x8 {
	lanes := simd.from_array(x)
	return simd.shuffle(lanes, lanes, 0, 1, 2, 3, 4, 5, 6, 7)
}

@(private = "file")
first_quad :: #force_inline proc(colors: Rgb8) -> [4]vmath.Vec3 {
	quad: texture.Rgb4
	for channel, c in colors {
		quad[c] = simd.shuffle(channel, channel, 0, 1, 2, 3)
	}
	return texture.rgb4_lanes(quad)
}

// One lookup of sample8.
sample :: proc(environment: ^Map, u, v, lod: f32) -> vmath.Vec3 {
	return sample_quad4(environment, u, v, lod)[0]
}

// The strongest light of a panorama, which is no longer part of its maps.
Sun :: struct {
	toward:    vmath.Vec3, // unit
	radiance:  vmath.Vec3, // of a directional light
	size:      f32, // radians from its middle to its edge
	// A lamp or window too large for a highlight: the reflections still show it.
	reflected: bool,
}

// The brightness of a linear colour.
luminance :: proc(c: [3]f32) -> f32 {
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
}
