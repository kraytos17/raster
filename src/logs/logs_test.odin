package logs

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"

@(private = "file")
make_dir :: proc(t: ^testing.T) -> string {
	dir, err := os.make_directory_temp("", "raster-logs-*", context.temp_allocator)
	testing.expect(t, err == nil, "temporary directory")
	return dir
}

// A logger that writes everything to a file in `dir` and keeps the console in another.
@(private = "file")
begin :: proc(t: ^testing.T, dir: string, file := Level.Trace, console := Level.Off) -> ^Logger {
	l := new(Logger)
	err: os.Error
	l.console, err = os.create(fmt.tprintf("%s/console", dir))
	testing.expect(t, err == nil, "console file")
	config := Config{everything(console), everything(file), fmt.tprintf("%s/log", dir)}
	start(l, config, "")
	return l
}

@(private = "file")
end :: proc(l: ^Logger, ok := true) {
	stop(l, ok)
	os.close(l.console)
	free(l)
}

@(private = "file")
read :: proc(t: ^testing.T, dir, name: string) -> string {
	path := fmt.tprintf("%s/%s", dir, name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", path, err)
	return string(data)
}

@(private = "file")
say :: proc(l: ^Logger, level: Level, format: string, args: ..any, loc := #caller_location) {
	emit(l, level, .Render, format, args, loc)
}

@(test)
test_filters_are_read :: proc(t: ^testing.T) {
	plain, ok := parse_filter("debug", .Off)
	testing.expect(t, ok && plain == everything(.Debug), "one level is for all")

	one, one_ok := parse_filter("render=trace", .Warning)
	want := everything(.Warning)
	want[.Render] = .Trace
	testing.expect(t, one_ok && one == want, "the rest keeps the fallback")

	mixed, mixed_ok := parse_filter(" sdl=off , info, render = warn", .Trace)
	want = everything(.Info)
	want[.Sdl], want[.Render] = .Off, .Warning
	testing.expect(t, mixed_ok && mixed == want, "in any order, with spaces")

	rejected := []string {
		"",
		"loud",
		"info,",
		",info",
		"info,debug",
		"render=",
		"=info",
		"render",
		"render=trace,render=info",
		"kitchen=info",
		"Info",
	}
	for bad in rejected {
		_, accepted := parse_filter(bad, .Info)
		testing.expectf(t, !accepted, "%q is refused", bad)
	}
}

@(test)
test_levels_are_kept_apart_by_area_and_place :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir, .Info, .Error)
	l.config.file[.Sdl] = .Off
	say(l, .Debug, "quiet")
	say(l, .Info, "heard")
	say(l, .Error, "loud")
	emit(l, .Error, .Sdl, "not in the file", nil, #location())
	end(l)

	log, console := read(t, dir, "log"), read(t, dir, "console")
	testing.expect(t, !strings.contains(log, "quiet"), "below the file's level")
	testing.expect(t, strings.contains(log, "heard") && strings.contains(log, "loud"), "above it")
	testing.expect(t, !strings.contains(log, "not in the file"), "an area turned off")
	testing.expect_value(
		t,
		console,
		"raster-odin: error: render: loud\nraster-odin: error: sdl: not in the file\n",
	)
}

@(test)
test_lines_hold_every_part_and_cannot_be_broken :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir)
	loc := runtime.Source_Code_Location{"/src/tiled/prepare.odin", 107, 1, "worker"}
	emit(l, .Error, .Render, "mesh %q\n\x1b[31mred\x7f", {"héllo"}, loc)
	end(l)

	lines := strings.split_lines(read(t, dir, "log"), context.temp_allocator)
	fields := strings.fields(lines[0], context.temp_allocator)
	testing.expect(t, strings.contains(fields[0], "."), "seconds")
	want := []string{"ERROR", "render"}
	testing.expectf(t, fields[1] == want[0] && fields[2] == want[1], "%v", fields)
	testing.expect(
		t,
		strings.has_suffix(lines[0], `mesh "héllo"  [31mred  [prepare.odin:107 worker]`),
		lines[0],
	)
	testing.expect(t, strings.contains(lines[1], "errors: 1,"), "the end counts them")
	testing.expect_value(t, len(lines), 3)
}

@(test)
test_threads_do_not_mix_their_lines :: proc(t: ^testing.T) {
	THREADS :: 8
	LINES :: 500

	dir := make_dir(t)
	defer os.remove_all(dir)
	Work :: struct {
		l:      ^Logger,
		number: int,
	}
	l := begin(t, dir)
	work: [THREADS]Work
	threads: [THREADS]^thread.Thread
	for &w, i in work {
		w = {l, i + 1}
		threads[i] = thread.create_and_start_with_data(&w, proc(data: rawptr) {
			w := (^Work)(data)
			name_thread("worker", w.number)
			for i in 0 ..< LINES {
				say(w.l, .Debug, "line %d of %d, end", i, w.number)
			}
		})
	}
	for worker in threads {
		thread.join(worker)
		thread.destroy(worker)
	}
	end(l)

	next: [THREADS + 1]int
	log := read(t, dir, "log")
	for line in strings.split_lines_iterator(&log) {
		if strings.contains(line, "run ended") {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		number, i := 0, 0
		for digit in fields[4] {
			number = number * 10 + int(digit - '0')
		}
		for digit in fields[7] {
			i = i * 10 + int(digit - '0')
		}
		testing.expectf(t, strings.contains(line, fmt.tprintf("of %d, end [", number)), "%s", line)
		testing.expect_value(t, i, next[number])
		next[number] += 1
	}
	for lines in next[1:] {
		testing.expect_value(t, lines, LINES)
	}
}

@(test)
test_the_latest_records_are_kept_in_order :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir)
	defer end(l)
	out := make([]Record, 300, context.temp_allocator)
	testing.expect_value(t, latest(l, out), 0)
	for i in 1 ..= 300 {
		say(l, .Debug, "not kept %d", i)
		say(l, .Info, "number %d", i)
	}

	testing.expect_value(t, latest(l, out), 256)
	for record, i in out[:256] {
		want := fmt.tprintf("number %d", 300 - 255 + i)
		text := out[i].text
		testing.expect_value(t, string(text[:record.length]), want)
	}
	testing.expect_value(t, latest(l, out[:2]), 2)
	testing.expect_value(t, out[1].number, 300)

	testing.expect_value(t, l.alert.number, 0)
	say(l, .Warning, "careful")
	emit(l, .Error, .Sdl, "ignored", nil, #location())
	testing.expect_value(t, l.alert.number, 301)
}

@(test)
test_repeated_messages_are_counted :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir)
	for _ in 0 ..< 5 {
		say(l, .Warning, "again")
	}
	say(l, .Error, "again")
	say(l, .Error, "again")
	end(l)

	log := read(t, dir, "log")
	testing.expect_value(t, strings.count(log, "  again ["), 2)
	testing.expect(t, strings.contains(log, "last message repeated 4 times ["), log)
	testing.expect(t, strings.contains(log, "last message repeated 1 time ["), log)
	testing.expect(t, strings.contains(log, "errors: 2, warnings: 5"), "repeats count")
}

@(test)
test_the_console_can_be_held :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir, console = .Info)
	l.holding = true
	for i in 0 ..< 1000 {
		say(l, .Info, "held %d", i)
	}
	testing.expect_value(t, read(t, dir, "console"), "")
	emit(l, .Fatal, .App, "cannot wait", nil, #location())
	testing.expect(t, strings.contains(read(t, dir, "console"), "cannot wait"), "fatal goes out")
	lost := l.held_lost
	release(l)
	say(l, .Info, "free")
	console := read(t, dir, "console")
	testing.expect(t, lost > 0, "more than fits")
	note := fmt.tprintf("raster-odin: %d more lines are only in the log file\n", lost)
	testing.expect(t, strings.contains(console, note), "says how many are missing")
	testing.expect_value(t, strings.count(console, "held "), 1000 - lost)
	testing.expect(t, strings.has_suffix(console, "render: free\n"), "goes on")
	end(l)
}

@(test)
test_a_full_file_keeps_what_matters :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := begin(t, dir)
	l.limit = 1000
	for i in 0 ..< 100 {
		say(l, .Debug, "filler %d", i)
	}
	say(l, .Warning, "still here")
	end(l, false)

	log := read(t, dir, "log")
	testing.expect(t, strings.count(log, "filler") < 20, "debug stops")
	testing.expect_value(t, strings.count(log, "the file is full"), 1)
	testing.expect(t, strings.contains(log, "still here"), "a warning does not")
	console := read(t, dir, "console")
	testing.expect_value(t, console, fmt.tprintf("raster-odin: details are in %s/log\n", dir))
}

@(test)
test_only_the_newest_files_stay :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	for day in 10 ..< 22 {
		name := fmt.tprintf("%s/raster-202001%d-000000Z-1.log", dir, day)
		testing.expect(t, os.write_entire_file(name, "old") == nil, "old file")
	}
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/mine.log", dir), "x") == nil, "other")

	l := new(Logger)
	start(l, {everything(.Off), everything(.Debug), ""}, dir)
	testing.expect(t, strings.has_prefix(l.path, dir), l.path)
	info, stat_err := os.stat(l.path, context.temp_allocator)
	testing.expect(t, stat_err == nil && info.mode == {.Read_User, .Write_User}, "private")
	stop(l, true)
	free(l)

	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect(t, err == nil, "listed")
	oldest, logs := "", 0
	for file in infos {
		if strings.has_prefix(file.name, "raster-") {
			logs += 1
			if oldest == "" || file.name < oldest {
				oldest = file.name
			}
		}
	}
	testing.expect_value(t, logs, FILES_KEPT)
	testing.expect_value(t, len(infos), FILES_KEPT + 1)
	testing.expect_value(t, oldest, "raster-20200113-000000Z-1.log")
}

@(test)
test_a_file_that_cannot_be_made_is_only_a_warning :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer os.remove_all(dir)
	l := new(Logger)
	l.console, _ = os.create(fmt.tprintf("%s/console", dir))
	start(l, {everything(.Warning), everything(.Debug), "/no/such/place/log"}, "")
	say(l, .Error, "still told")
	testing.expect_value(t, l.path, "")
	end(l)
	console := read(t, dir, "console")
	testing.expect(
		t,
		strings.has_prefix(console, `raster-odin: warning: app: no log file: cannot open "/no/`),
		console,
	)
	testing.expect(t, strings.contains(console, "still told"), "goes on without")
}

@(test)
test_nothing_is_logged_before_the_start :: proc(t: ^testing.T) {
	error(.Render, "nobody listens")
	testing.expect_value(t, count(), 0)
	testing.expect(t, !wanted(.Fatal, .App), "nothing is wanted")
}

@(test)
test_text_is_cut_between_letters :: proc(t: ^testing.T) {
	text := transmute([]u8)string("aé…z")
	for want, limit in ([]int{0, 1, 1, 3, 3, 3, 6, 7, 7}) {
		testing.expect_value(t, whole_runes(text, limit), want)
	}
}
