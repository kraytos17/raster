package executor

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import "src:logs"

MAX_WORKERS :: 32

// One tile's work. Context/fire-and-forget: execute blocks until every tile
// is done, so the context may point at the caller's stack.
Work_Fn :: #type proc(ctx: rawptr, tile: int)

// Asked by the calling thread between the tiles of an interruptible dispatch.
Stop_Fn :: #type proc(data: rawptr) -> bool

// Persistent tile workers with an atomic work index. Worker count is total
// concurrency including the calling thread, which participates in every
// dispatch; storage is retained between frames, so steady-state rendering
// allocates nothing.
Executor :: struct {
	workers:       [dynamic]^thread.Thread,
	worker_args:   [dynamic]Executor_Worker_Arg,
	execute_mutex: sync.Mutex,
	state_mutex:   sync.Mutex,
	work_avail:    sync.Cond,
	work_done:     sync.Cond,
	next_tile:     int, // atomic fetch-add index
	tile_count:    int,
	remaining:     int, // background workers still running, under state_mutex
	generation:    uint,
	stopping:      bool,
	user:          rawptr,
	function:      Work_Fn,
	stop:          Stop_Fn, // nil: nothing interrupts
	stop_data:     rawptr,
	stopped:       bool, // `stop` said so; only the calling thread uses it
	allocator:     runtime.Allocator,
}

Executor_Worker_Arg :: struct {
	executor: ^Executor,
	index:    int, // 1-based: the calling thread is worker 0
}

// Static contiguous partition of [0, item_count) across worker_count
// workers: concatenating every worker's range in order reproduces the input
// order, keeping per-tile triangle order deterministic.
partition_range :: proc(item_count, worker_count, worker_index: int) -> (begin, end: int) {
	if worker_count <= 0 || worker_index >= worker_count {
		return 0, 0
	}

	chunk := item_count / worker_count
	remainder := item_count % worker_count
	begin = worker_index * chunk + min(worker_index, remainder)
	end = begin + chunk + (1 if worker_index < remainder else 0)
	return begin, end
}

// CPUs visible to this process.
hardware_concurrency :: proc() -> int {
	return os.get_processor_core_count()
}

// Worker count: an explicit positive request wins but stays capped;
// otherwise RASTER_WORKERS, if positive, wins capped; otherwise hardware
// concurrency clamped into range.
resolve_workers :: proc(hardware, requested: int) -> int {
	if requested > 0 {
		return min(requested, MAX_WORKERS)
	}
	if env := tile_workers_env(); env > 0 {
		return min(env, MAX_WORKERS)
	}
	return clamp(hardware, 1, MAX_WORKERS)
}

@(private = "file")
tile_workers_env :: proc() -> int {
	text := os.get_env("RASTER_WORKERS", context.temp_allocator)
	if len(text) == 0 {
		return 0
	}

	value, ok := strconv.parse_int(text)
	if !ok || value < 0 {
		logs.warn(.App, "RASTER_WORKERS=%q is not a number of 0 or more, ignored", text)
		return 0
	}
	return value
}

// Total concurrency including the calling thread.
concurrency :: proc(e: ^Executor) -> int {
	return len(e.workers) + 1
}

// Starts the background workers (concurrency - 1 threads). Zero or negative
// concurrency means serial: execute still works, running every tile on the
// caller. Returns false if a thread fails to start.
init :: proc(e: ^Executor, concurrency: int, allocator := context.allocator) -> bool {
	e^ = Executor {
		allocator = allocator,
	}

	workers := 1 if concurrency <= 0 else concurrency
	e.workers = make([dynamic]^thread.Thread, 0, max(workers - 1, 0), allocator)
	e.worker_args = make([dynamic]Executor_Worker_Arg, 0, max(workers - 1, 0), allocator)
	for index in 1 ..< workers {
		append(&e.worker_args, Executor_Worker_Arg{executor = e, index = index})
		arg := &e.worker_args[len(e.worker_args) - 1]
		worker := thread.create_and_start_with_data(arg, executor_worker, context)
		if worker == nil {
			destroy(e)
			return false
		}
		append(&e.workers, worker)
	}
	return true
}

destroy :: proc(e: ^Executor) {
	sync.mutex_lock(&e.state_mutex)
	e.stopping = true
	sync.mutex_unlock(&e.state_mutex)
	sync.cond_broadcast(&e.work_avail)
	for worker in e.workers {
		thread.join(worker)
		thread.destroy(worker)
	}

	delete(e.workers)
	delete(e.worker_args)
	e^ = Executor {
		allocator = e.allocator,
	}
}

// Runs tile_count tiles of work, blocking until every tile is done. The
// calling thread takes tiles alongside the background workers. The typed
// pair crosses into the persistent Tile_Fn storage at this single cast;
// Executor itself stays type-erased (it outlives individual calls).
execute :: proc(
	$Ctx: typeid,
	e: ^Executor,
	tile_count: int,
	ctx: ^Ctx,
	work: proc(ctx: ^Ctx, tile_index: int),
) {
	dispatch(e, tile_count, ctx, cast(Work_Fn)work, false)
}

// `execute` for work that may be left half done: once `stop` of `stop_when` says so,
// no more tiles are taken, here and in every later call of this.
execute_interruptible :: proc(
	$Ctx: typeid,
	e: ^Executor,
	tile_count: int,
	ctx: ^Ctx,
	work: proc(ctx: ^Ctx, tile_index: int),
) {
	if !e.stopped {
		dispatch(e, tile_count, ctx, cast(Work_Fn)work, e.stop != nil)
	}
}

// Sets what may interrupt `execute_interruptible` from now on, nil for nothing.
stop_when :: proc(e: ^Executor, stop: Stop_Fn, data: rawptr) {
	e.stop, e.stop_data, e.stopped = stop, data, false
}

@(private = "file")
dispatch :: proc(e: ^Executor, tile_count: int, ctx: rawptr, work: Work_Fn, interruptible: bool) {
	sync.mutex_lock(&e.execute_mutex)
	defer sync.mutex_unlock(&e.execute_mutex)
	if tile_count <= 0 {
		return
	}

	sync.mutex_lock(&e.state_mutex)
	e.tile_count = tile_count
	e.user = ctx
	e.function = work
	sync.atomic_store(&e.next_tile, 0)
	e.remaining = len(e.workers)
	e.generation += 1

	sync.mutex_unlock(&e.state_mutex)
	sync.cond_broadcast(&e.work_avail)
	if interruptible {
		run_until_stopped(e)
	} else {
		executor_run_tiles(e)
	}

	sync.mutex_lock(&e.state_mutex)
	for e.remaining > 0 {
		sync.cond_wait(&e.work_done, &e.state_mutex)
	}

	sync.mutex_unlock(&e.state_mutex)
	e.user = nil
	e.function = nil
}

@(private = "file")
executor_run_tiles :: proc(e: ^Executor) {
	for {
		tile := sync.atomic_add(&e.next_tile, 1)
		if tile >= e.tile_count {
			return
		}
		e.function(e.user, tile)
	}
}

// executor_run_tiles for the calling thread, which also asks whether to go on.
@(private = "file")
run_until_stopped :: proc(e: ^Executor) {
	for {
		if e.stop(e.stop_data) {
			e.stopped = true
			sync.atomic_store(&e.next_tile, e.tile_count)
			return
		}

		tile := sync.atomic_add(&e.next_tile, 1)
		if tile >= e.tile_count {
			return
		}
		e.function(e.user, tile)
	}
}

@(private = "file")
executor_worker :: proc(data: rawptr) {
	arg := (^Executor_Worker_Arg)(data)
	logs.name_thread("worker", arg.index)
	e := arg.executor
	observed: uint
	for {
		sync.mutex_lock(&e.state_mutex)
		for !e.stopping && e.generation == observed {
			sync.cond_wait(&e.work_avail, &e.state_mutex)
		}
		if e.stopping {
			sync.mutex_unlock(&e.state_mutex)
			return
		}

		observed = e.generation
		sync.mutex_unlock(&e.state_mutex)
		executor_run_tiles(e)
		sync.mutex_lock(&e.state_mutex)
		e.remaining -= 1
		if e.remaining == 0 {
			sync.cond_signal(&e.work_done)
		}
		sync.mutex_unlock(&e.state_mutex)
	}
}

// One-off fan-out for load-time work: extra threads plus the caller, who runs
// index 0. A thread that fails to start leaves its share to the others; the
// caller is told how many did not start.
fan_out :: proc(
	threads: int,
	data: ^$T,
	work: proc(data: ^T, worker: int),
	name: string,
	init_context: Maybe(runtime.Context) = nil,
) -> (
	missing: int,
) {
	extra := clamp(threads, 0, MAX_WORKERS - 1)
	args: [MAX_WORKERS - 1]Fan_Out_Arg
	started: [MAX_WORKERS - 1]^thread.Thread
	has_context := init_context != nil
	for index in 0 ..< extra {
		args[index] = {
			data         = data,
			index        = index + 1,
			work         = cast(Fan_Out_Fn)work,
			name         = name,
			init_context = init_context.? or_else {},
			has_context  = has_context,
		}

		started[index] = thread.create_and_start_with_data(&args[index], fan_out_thread)
		if started[index] == nil {
			missing += 1
		}
	}

	work(data, 0)
	for started_thread in started {
		if started_thread != nil {
			thread.join(started_thread)
			thread.destroy(started_thread)
		}
	}
	return missing
}

Fan_Out_Fn :: #type proc(data: rawptr, worker: int)

@(private = "file")
Fan_Out_Arg :: struct {
	data:         rawptr,
	index:        int,
	work:         Fan_Out_Fn,
	name:         string,
	init_context: runtime.Context,
	has_context:  bool,
}

@(private = "file")
fan_out_thread :: proc(data: rawptr) {
	arg := (^Fan_Out_Arg)(data)
	if arg.has_context {
		context = arg.init_context
	}

	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread(arg.name)
	arg.work(arg.data, arg.index)
}

// Runs `count` independent work items on the executor, or inline without one.
dispatch :: proc(
	$Ctx: typeid,
	executor: ^Executor,
	count: int,
	ctx: ^Ctx,
	work: proc(ctx: ^Ctx, index: int),
) {
	if executor == nil {
		for index in 0 ..< count {
			work(ctx, index)
		}
		return
	}
	execute(Ctx, executor, count, ctx, work)
}

// Row-band dispatch: work over [first, last) rows, `band` rows at a time.
band_count :: #force_inline proc(rows, band: int) -> int {
	return (rows + band - 1) / band
}

Rows_Job :: struct($Ctx: typeid) {
	ctx:        ^Ctx,
	work:       proc(ctx: ^Ctx, first, last: int),
	rows, band: int,
}

@(private = "file")
rows_tile :: proc(job: ^Rows_Job($Ctx), index: int) {
	first := index * job.band
	job.work(job.ctx, first, min(first + job.band, job.rows))
}

// Runs `work` over row bands of `rows` rows, blocking until all are done.
execute_rows :: proc(
	$Ctx: typeid,
	e: ^Executor,
	rows, band: int,
	ctx: ^Ctx,
	work: proc(ctx: ^Ctx, first, last: int),
	interruptible := false,
) {
	if rows <= 0 || band <= 0 {
		return
	}
	job := Rows_Job(Ctx) {
		ctx  = ctx,
		work = work,
		rows = rows,
		band = band,
	}

	count := band_count(rows, band)
	if interruptible {
		execute_interruptible(Rows_Job(Ctx), e, count, &job, rows_tile)
	} else {
		execute(Rows_Job(Ctx), e, count, &job, rows_tile)
	}
}
