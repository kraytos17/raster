package window

// Drawing off the window's thread, so that it keeps up with the mouse and the display
// however long a frame takes. The painter's thread reads the Shot it was given and what
// that points to, and nothing else of the window. Whatever a shot may point to is only
// changed after `still`.

import "core:sync"
import "core:thread"
import "core:time"
import "src:app/scene"
import "src:executor"
import "src:framebuffer"
import "src:logs"
import "src:tiled"

// What frames are drawn with. Only used while no other thread draws.
@(private)
Canvas :: struct {
	tiles:   ^tiled.Renderer,
	fb:      ^framebuffer.Framebuffer,
	samples: ^framebuffer.Framebuffer,
	average: ^framebuffer.Accumulator, // of a resting view
}

// A finished shot. The pixels are its own.
@(private)
Drawn :: struct {
	shot:       Shot,
	failure:    scene.Failure,
	pixels:     [dynamic]u32,
	relief:     Relief,
	stages:     [Stage]f32, // milliseconds each took
	ms:         f32,
	anim_count: int,
	first:      bool, // later ones may reuse its pixels, but it had none to reuse
}

@(private)
Painter :: struct {
	canvas:        Canvas,
	thread:        ^thread.Thread, // nil: shots are drawn as they are asked for
	mutex:         sync.Mutex, // for all below
	asked:         sync.Cond, // the painter waits for it
	told:          sync.Cond, // the window waits for it
	next:          Shot, // if has_next
	current:       Shot_Kind, // while busy
	current_fresh: bool,
	done:          Drawn, // if has_done
	has_next:      bool,
	busy:          bool,
	has_done:      bool,
	discard:       bool, // the shot being drawn is not wanted any more
	stop:          bool,
	work, spare:   Drawn, // of the painter and of the window, swapped with `done`
}

// Starts drawing in the background. Without a thread everything still works, but slower
// frames hold up the window.
@(private)
painter_start :: proc(p: ^Painter) {
	// They would fill every CPU, and the window with its display wait in line.
	executor.workers_give_way(&p.canvas.tiles.state.executor)
	p.thread = thread.create_and_start_with_data(p, painter_run)
	if p.thread == nil {
		logs.warn(.Render, "no thread to draw on, slow frames will hold up the window")
	}
}

@(private)
painter_destroy :: proc(p: ^Painter) {
	if p.thread != nil {
		sync.mutex_lock(&p.mutex)
		p.stop, p.discard, p.has_next = true, true, false
		tiled.abandon(p.canvas.tiles, true)
		sync.cond_broadcast(&p.asked)
		sync.mutex_unlock(&p.mutex)
		thread.join(p.thread)
		thread.destroy(p.thread)
		p.thread = nil
		tiled.abandon(p.canvas.tiles, false)
	}
	for drawn in ([]^Drawn{&p.done, &p.work, &p.spare}) {
		delete(drawn.pixels)
		relief_destroy(&drawn.relief)
	}
	p^ = {}
}

@(private = "file")
painter_run :: proc(data: rawptr) {
	context.assertion_failure_proc = logs.failed_assertion
	logs.name_thread("painter")
	executor.give_way()
	p := (^Painter)(data)
	sync.mutex_lock(&p.mutex)
	defer sync.mutex_unlock(&p.mutex)
	for {
		for !p.stop && !p.has_next {
			sync.cond_wait(&p.asked, &p.mutex)
		}
		if p.stop {
			return
		}

		p.work.shot, p.has_next = p.next, false
		p.current, p.current_fresh = p.work.shot.kind, p.work.shot.fresh
		p.busy, p.discard = true, false
		tiled.abandon(p.canvas.tiles, false)
		sync.mutex_unlock(&p.mutex)
		draw_shot(&p.canvas, &p.work)
		free_all(context.temp_allocator)
		sync.mutex_lock(&p.mutex)

		// The next shot can start as soon as the window has room for this one.
		for p.has_done && !p.discard {
			sync.cond_wait(&p.asked, &p.mutex)
		}
		if p.discard {
			// Its pixels were left unfinished.
			tiled.forget_history(p.canvas.tiles)
		} else {
			p.work, p.done = p.done, p.work
			p.has_done = true
		}

		p.busy = false
		sync.cond_broadcast(&p.told)
	}
}

// Asks for `shot`, in place of one that was not begun.
@(private)
painter_ask :: proc(p: ^Painter, shot: Shot) {
	if p.thread == nil {
		p.done.shot = shot
		draw_shot(&p.canvas, &p.done)
		p.has_done = true
		return
	}

	sync.guard(&p.mutex)
	shot := shot
	if p.has_next {
		shot.changed ||= p.next.changed
		shot.fresh ||= p.next.fresh
	}

	p.next, p.has_next = shot, true
	if p.busy && p.current == .Sample && shot.kind != .Sample {
		// The view it refines is gone.
		p.discard = true
		tiled.abandon(p.canvas.tiles, true)
	}
	sync.cond_broadcast(&p.asked)
}

// Whether a shot that is asked for now would replace another.
@(private)
painter_has_next :: proc(p: ^Painter) -> bool {
	sync.guard(&p.mutex)
	return p.has_next
}

// The latest finished shot, valid until the next call. Waits for one up to `patience`.
@(private)
painter_take :: proc(p: ^Painter, patience: time.Duration = 0) -> (drawn: ^Drawn, ok: bool) {
	sync.guard(&p.mutex)
	start := time.tick_now()
	for !p.has_done && (p.busy || p.has_next) {
		left := patience - time.tick_since(start)
		if left <= 0 {
			break
		}
		sync.cond_wait_with_timeout(&p.told, &p.mutex, left)
	}
	if !p.has_done {
		return nil, false
	}

	p.spare, p.done = p.done, p.spare
	p.has_done = false
	sync.cond_broadcast(&p.asked)
	return &p.spare, true
}

// Stops drawing and throws away what was asked for and not shown yet. Tells if there was
// anything, and if the first picture of a model was among it.
@(private)
painter_still :: proc(p: ^Painter) -> (lost, fresh: bool) {
	sync.guard(&p.mutex)
	lost = p.has_next || p.busy || p.has_done
	fresh =
		p.has_next && p.next.fresh || p.busy && p.current_fresh || p.has_done && p.done.shot.fresh

	p.has_next = false
	if p.busy {
		p.discard = true
		tiled.abandon(p.canvas.tiles, true)
		sync.cond_broadcast(&p.asked)
		for p.busy {
			sync.cond_wait(&p.told, &p.mutex)
		}
		tiled.abandon(p.canvas.tiles, false)
	}

	p.has_done = false
	return lost, fresh
}

// To be called before anything a shot can point to is changed, or drawn with elsewhere.
@(private)
still :: proc(d: ^State) {
	if lost, fresh := painter_still(&d.painter); lost {
		d.unseen, d.forget = true, true
		d.fresh ||= fresh
		d.sample_next = 0
	}
}
