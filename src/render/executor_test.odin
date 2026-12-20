package render

import "core:sync"
import "core:testing"

Count_Ctx :: struct {
	seen:  [32]int,
	total: int,
}

count_tile_worker :: proc(ctx: ^Count_Ctx, tile: int) {
	counts := ctx
	sync.atomic_add(&counts.seen[tile], 1)
	sync.atomic_add(&counts.total, 1)
}

@(test)
test_executor_runs_each_tile_once :: proc(t: ^testing.T) {
	for concurrency in ([3]int{0, 1, 4}) {
		executor: Tile_Executor
		ok := executor_init(&executor, concurrency)
		testing.expect(t, ok, "executor init")
		defer executor_destroy(&executor)

		counts: Count_Ctx
		executor_execute(Count_Ctx, &executor, 32, &counts, count_tile_worker)
		testing.expect_value(t, sync.atomic_load(&counts.total), 32)
		for tile in 0 ..< 32 {
			testing.expect_value(t, sync.atomic_load(&counts.seen[tile]), 1)
		}
	}
}

@(test)
test_partition_range_covers_without_overlap :: proc(t: ^testing.T) {
	for workers in 1 ..= 5 {
		total := 0
		for w in 0 ..< workers {
			begin, end := partition_range(17, workers, w)
			testing.expect(t, begin <= end, "partition begin <= end")
			total += end - begin
		}
		testing.expect_value(t, total, 17)
	}
	begin, end := partition_range(17, 3, 3)
	testing.expect_value(t, begin, 0)
	testing.expect_value(t, end, 0)
}
