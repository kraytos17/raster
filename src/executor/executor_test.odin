package executor

import "core:os"
import "core:sync"
import "core:testing"

@(private = "file")
Count_Ctx :: struct {
	seen: [64]int,
}

@(private = "file")
count_tile :: proc(ctx: ^Count_Ctx, tile: int) {
	sync.atomic_add(&ctx.seen[tile], 1)
}

// Every tile runs exactly once and no other, on an executor used again and
// again with different tile counts.
@(test)
test_execute_runs_each_tile_exactly_once :: proc(t: ^testing.T) {
	for workers in ([]int{-1, 0, 1, 4}) {
		executor: Executor
		testing.expect(t, init(&executor, workers), "init")
		defer destroy(&executor)
		testing.expect_value(t, concurrency(&executor), max(workers, 1))

		for tiles in ([]int{64, 0, 1, 3, 64, -5, 7}) {
			counts: Count_Ctx
			execute(Count_Ctx, &executor, tiles, &counts, count_tile)
			for tile in 0 ..< len(counts.seen) {
				want := 1 if tile < tiles else 0
				got := sync.atomic_load(&counts.seen[tile])
				testing.expectf(
					t,
					got == want,
					"%d workers, %d tiles: tile %d ran %d times",
					workers,
					tiles,
					tile,
					got,
				)
			}
		}
	}
}

@(test)
test_dispatch_without_an_executor_runs_in_order :: proc(t: ^testing.T) {
	order: [dynamic]int
	defer delete(order)
	record :: proc(order: ^[dynamic]int, index: int) {
		append(order, index)
	}
	dispatch([dynamic]int, nil, 4, &order, record)
	testing.expect_value(t, len(order), 4)
	for index, i in order {
		testing.expect_value(t, index, i)
	}
}

// Concatenating the workers' ranges in order gives [0, count), evenly shared.
@(test)
test_partition_ranges_tile_the_items_in_order :: proc(t: ^testing.T) {
	for count in ([]int{0, 1, 5, 17, 64}) {
		for workers in 1 ..= 7 {
			next := 0
			for w in 0 ..< workers {
				begin, end := partition_range(count, workers, w)
				size := end - begin
				testing.expectf(
					t,
					begin == next && (size == count / workers || size == count / workers + 1),
					"%d items, worker %d of %d: [%d, %d)",
					count,
					w,
					workers,
					begin,
					end,
				)
				next = end
			}
			testing.expect_value(t, next, count)
		}
	}
}

@(test)
test_partition_range_outside_the_workers_is_empty :: proc(t: ^testing.T) {
	for worker in ([][2]int{{3, 3}, {0, 0}, {-1, 0}}) {
		begin, end := partition_range(17, worker[0], worker[1])
		testing.expect_value(t, [2]int{begin, end}, [2]int{0, 0})
	}
}

// The only test of the package that reads or writes the environment.
@(test)
test_worker_count_prefers_request_then_environment_then_hardware :: proc(t: ^testing.T) {
	former, had := os.lookup_env_alloc("RASTER_WORKERS", context.temp_allocator)
	defer if had {
		os.set_env("RASTER_WORKERS", former)
	} else {
		os.unset_env("RASTER_WORKERS")
	}

	Case :: struct {
		env:                       string,
		hardware, requested, want: int,
	}
	cases := []Case {
		{"", 8, 0, 8},
		{"", 0, 0, 1},
		{"", MAX_WORKERS + 1, 0, MAX_WORKERS},
		{"", 8, 3, 3},
		{"", 8, MAX_WORKERS + 1, MAX_WORKERS},
		{"", 8, -1, 8},
		{"5", 8, 0, 5},
		{"5", 8, 2, 2},
		{"1000", 8, 0, MAX_WORKERS},
		{"0", 8, 0, 8},
		{"-2", 8, 0, 8},
		{"four", 8, 0, 8},
	}
	for c in cases {
		if c.env == "" {
			os.unset_env("RASTER_WORKERS")
		} else {
			os.set_env("RASTER_WORKERS", c.env)
		}
		got := resolve_workers(c.hardware, c.requested)
		testing.expectf(t, got == c.want, "%v: got %d", c, got)
	}
}

@(private = "file")
Budget :: struct {
	left: int, // tiles until the stop
}

@(private = "file")
spent :: proc(data: rawptr) -> bool {
	budget := (^Budget)(data)
	budget.left -= 1
	return budget.left < 0
}

// A stop leaves the remaining tiles and every later interruptible call, but not the
// ordinary ones, and is over once lifted.
@(test)
test_a_stop_ends_interruptible_work_only :: proc(t: ^testing.T) {
	executor: Executor
	testing.expect(t, init(&executor, 1), "init")
	defer destroy(&executor)
	ran :: proc(counts: ^Count_Ctx) -> (total: int) {
		for &count in counts.seen {
			total += sync.atomic_load(&count)
		}
		return total
	}

	budget := Budget{5}
	stop_when(&executor, spent, &budget)
	first, later, ordinary, after: Count_Ctx
	execute_interruptible(Count_Ctx, &executor, 64, &first, count_tile)
	testing.expect(t, executor.stopped)
	testing.expect_value(t, ran(&first), 5)
	execute_interruptible(Count_Ctx, &executor, 64, &later, count_tile)
	testing.expect_value(t, ran(&later), 0)
	execute(Count_Ctx, &executor, 64, &ordinary, count_tile)
	testing.expect_value(t, ran(&ordinary), 64)

	stop_when(&executor, nil, nil)
	testing.expect(t, !executor.stopped)
	execute_interruptible(Count_Ctx, &executor, 64, &after, count_tile)
	testing.expect_value(t, ran(&after), 64)
}
