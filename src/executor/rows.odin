package executor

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
