package executor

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
