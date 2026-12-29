package main

import "core:fmt"
import "core:slice"
import "core:time"
import "src:texture"

Quad_Origin :: struct {
	x, y: u32,
}

FETCH_WIDTH :: 4096

FETCH_HEIGHT :: 4096

FETCH_GRID :: 2048

FETCH_QUADS :: FETCH_GRID * FETCH_GRID

run_fetch_pass :: proc(
	layout: texture.Layout,
	order: []Quad_Origin,
	texels: []u32,
	checksum: ^u64,
) -> f64 {
	start := time.now()
	for quad in order {
		x := int(quad.x)
		y := int(quad.y)
		checksum^ += u64(texels[texture.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x)])
		checksum^ += u64(texels[texture.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x + 1)])
		checksum^ += u64(texels[texture.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y + 1, x)])
		checksum^ += u64(
			texels[texture.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y + 1, x + 1)],
		)
	}
	return time.duration_milliseconds(time.since(start))
}

run_fetch_layout :: proc(name: string, layout: texture.Layout, order: []Quad_Origin) {
	span := texture.layout_span(layout, FETCH_WIDTH, FETCH_HEIGHT)
	storage := make([]u32, span, context.temp_allocator)
	for y in 0 ..< FETCH_HEIGHT {
		for x in 0 ..< FETCH_WIDTH {
			storage[texture.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x)] =
				u32(x * 17) ~ u32(y * 31)
		}
	}

	checksum: u64
	run_fetch_pass(layout, order, storage, &checksum)
	times := make([]f64, 7, context.temp_allocator)
	for i in 0 ..< 7 {
		times[i] = run_fetch_pass(layout, order, storage, &checksum)
	}

	slice.sort(times)
	median_ms := times[len(times) / 2]
	fmt.printf(
		"%s: median %.3f ms/pass, %.3f ns/quad (7 runs), checksum=%d\n",
		name,
		median_ms,
		median_ms * 1e6 / f64(FETCH_QUADS),
		checksum,
	)
}

run_fetch :: proc(args: []string) {
	layout_key := "" if len(args) < 1 else args[0]
	order_key := "" if len(args) < 2 else args[1]
	check_layout_key(layout_key)
	if order_key != "" && order_key != "sequential" && order_key != "shuffled" {
		bench_usage_error(
			fmt.tprintf("unknown order '%s': expected sequential or shuffled", order_key),
		)
	}
	fmt.printf(
		"mode=fetch, %dx%d RGBA texture (64 MiB), 1 warmups, 7 measured passes; time.now median\n",
		FETCH_WIDTH,
		FETCH_HEIGHT,
	)

	sequential_order := make_quad_order(false, context.temp_allocator)
	shuffled_order := make_quad_order(true, context.temp_allocator)
	for layout in texture.Layout {
		key := LAYOUT_KEYS[layout]
		if layout_key != "" && layout_key != key {
			continue
		}
		if order_key == "" || order_key == "sequential" {
			run_fetch_layout(fmt.tprintf("%s sequential", key), layout, sequential_order[:])
		}
		if order_key == "" || order_key == "shuffled" {
			run_fetch_layout(fmt.tprintf("%s shuffled", key), layout, shuffled_order[:])
		}
	}
}
