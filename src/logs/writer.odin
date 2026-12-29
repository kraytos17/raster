package logs

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:terminal"
import "core:time"

// Longer messages are cut.
@(private)
TEXT_BYTES :: 2048

@(private = "file")
LINE_BYTES :: TEXT_BYTES + 512

// The size of a file from which on it takes only Info and above.
@(private)
FILE_BYTES :: 64 << 20

// Files kept in the state directory, the one of this run included.
@(private)
FILES_KEPT :: 10

@(private)
Logger :: struct {
	mutex:            sync.Mutex, // over all below
	config:           Config,
	handle:           ^os.File, // nil without a file
	path:             string, // owned, "" without a file
	allocator:        runtime.Allocator, // of the path
	limit, written:   int, // bytes in the file
	full:             bool,
	started:          time.Tick,
	color:            bool, // on the console
	console:          ^os.File,
	holding:          bool,
	held:             [16384]u8, // for the console once it is released
	held_length:      int,
	held_lost:        int, // lines that did not fit
	ring:             [256]Record,
	count:            int, // of records ever put into the ring
	alert:            Record,
	warnings, errors: int,
	last:             [TEXT_BYTES]u8, // the last message, not written again when repeated
	last_length:      int,
	last_level:       Level,
	last_area:        Area,
	repeats:          int,
}

// Opens the file, a new one in `directory` unless the config names one.
@(private)
start :: proc(l: ^Logger, config: Config, directory: string) {
	l.config = config
	l.config.path = ""
	l.started = time.tick_now()
	l.limit = FILE_BYTES
	l.last_length = -1
	l.allocator = context.allocator
	if l.console == nil {
		l.console = os.stderr
	}

	l.color = terminal.color_enabled && terminal.is_terminal(l.console)
	if config.file == everything(.Off) {
		return
	}

	path := config.path
	err: os.Error
	if path == "" {
		if directory == "" {
			emit(
				l,
				.Warning,
				.App,
				"no log file: the state directory is unknown",
				nil,
				#location(),
			)
			return
		}

		err = os.make_directory_all(directory, {.Read_User, .Write_User, .Execute_User})
		if err == nil {
			remove_old_files(directory, FILES_KEPT - 1)
		}
		path = fmt.tprintf("%s/%s", directory, file_name(time.now(), os.get_pid()))
	}
	if err == nil {
		l.handle, err = os.open(path, {.Write, .Create, .Trunc}, {.Read_User, .Write_User})
	}
	if err != nil {
		l.handle = nil
		emit(l, .Warning, .App, "no log file: cannot open %q: %v", {path, err}, #location())
		return
	}
	l.path = strings.clone(path)
}

@(private)
stop :: proc(l: ^Logger, ok: bool) {
	seconds := time.duration_seconds(time.tick_since(l.started))
	emit(
		l,
		.Info,
		.App,
		"run ended after %.1f s, errors: %d, warnings: %d",
		{seconds, l.errors, l.warnings},
		#location(),
	)

	sync.guard(&l.mutex)
	flush_repeats(l)
	release(l)
	if !ok && l.handle != nil {
		fmt.fprintfln(l.console, "raster-odin: details are in %s", l.path)
	}
	if l.handle != nil {
		forget_crash_file(l.handle)
		os.close(l.handle)
		l.handle = nil
	}

	delete(l.path, l.allocator)
	l.path = ""
}

// Names sort by time.
@(private)
file_name :: proc(now: time.Time, process: int) -> string {
	year, month, day := time.date(now)
	hour, minute, second := time.clock(now)
	return fmt.tprintf(
		"raster-%04d%02d%02d-%02d%02d%02dZ-%d.log",
		year,
		int(month),
		day,
		hour,
		minute,
		second,
		process,
	)
}

// Leaves the `keep` newest files of earlier runs.
@(private = "file")
remove_old_files :: proc(directory: string, keep: int) {
	infos, err := os.read_all_directory_by_path(directory, context.temp_allocator)
	if err != nil {
		return
	}

	names := make([dynamic]string, context.temp_allocator)
	for info in infos {
		if strings.has_prefix(info.name, "raster-") && strings.has_suffix(info.name, ".log") {
			append(&names, info.name)
		}
	}

	slice.sort(names[:])
	for name in names[:max(len(names) - keep, 0)] {
		os.remove(fmt.tprintf("%s/%s", directory, name))
	}
}

// Does not allocate.
@(private)
emit :: proc(
	l: ^Logger,
	level: Level,
	area: Area,
	format: string,
	args: []any,
	loc: runtime.Source_Code_Location,
) {
	buffer: [TEXT_BYTES]u8 = ---
	text := fmt.bprintf(buffer[:], format, ..args)
	// Paths and driver messages must not break a line or steer the terminal.
	for &byte in buffer[:len(text)] {
		if byte < 0x20 || byte == 0x7F {
			byte = ' '
		}
	}

	sync.guard(&l.mutex)
	#partial switch level {
	case .Warning:
		l.warnings += 1
	case .Error, .Fatal:
		l.errors += 1
	}
	if level == l.last_level &&
	   area == l.last_area &&
	   text == string(l.last[:max(l.last_length, 0)]) &&
	   l.last_length >= 0 {
		l.repeats += 1
		return
	}

	flush_repeats(l)
	l.last_length = copy(l.last[:], text)
	l.last_level, l.last_area = level, area
	if level >= .Info {
		remember(l, level, area, text)
	}
	write(l, level, area, text, loc)
}

@(private = "file")
flush_repeats :: proc(l: ^Logger) {
	if l.repeats == 0 {
		return
	}

	buffer: [64]u8 = ---
	text := fmt.bprintf(
		buffer[:],
		"last message repeated %d %s",
		l.repeats,
		"time" if l.repeats == 1 else "times",
	)

	l.repeats = 0
	write(l, l.last_level, l.last_area, text, #location())
}

// Puts a record into the ring and, if it is one, the last alert.
@(private = "file")
remember :: proc(l: ^Logger, level: Level, area: Area, text: string) {
	l.count += 1
	record := &l.ring[(l.count - 1) % len(l.ring)]
	record.seconds = time.duration_seconds(time.tick_since(l.started))
	record.frame = intrinsics.atomic_load_explicit(&frame, .Relaxed)
	record.number = l.count
	record.level, record.area = level, area
	record.length = whole_runes(transmute([]u8)text, len(record.text))
	copy(record.text[:], text[:record.length])
	// SDL's own complaints are not worth interrupting anyone for.
	if level >= .Warning && area != .Sdl {
		l.alert = record^
	}
}

@(private)
latest :: proc(l: ^Logger, out: []Record) -> int {
	sync.guard(&l.mutex)
	kept := min(l.count, len(l.ring), len(out))
	for i in 0 ..< kept {
		out[i] = l.ring[(l.count - kept + i) % len(l.ring)]
	}
	return kept
}

// How many bytes of `text` fit into `limit` without cutting a letter.
@(private)
whole_runes :: proc(text: []u8, limit: int) -> int {
	if len(text) <= limit {
		return len(text)
	}

	end := max(limit, 0)
	for end > 0 && text[end] & 0xC0 == 0x80 {
		end -= 1
	}
	return end
}

@(private = "file")
write :: proc(
	l: ^Logger,
	level: Level,
	area: Area,
	text: string,
	loc: runtime.Source_Code_Location,
) {
	if level >= l.config.console[area] {
		write_console(l, level, area, text)
	}
	if l.handle != nil && level >= l.config.file[area] && !(l.full && level < .Info) {
		write_file(l, level, area, text, loc)
	}
}

@(private = "file")
write_console :: proc(l: ^Logger, level: Level, area: Area, text: string) {
	RED :: "\x1b[31m"
	YELLOW :: "\x1b[33m"

	color, plain := "", ""
	if l.color && level >= .Warning {
		color, plain = YELLOW if level == .Warning else RED, "\x1b[0m"
	}

	buffer: [LINE_BYTES]u8 = ---
	line := fmt.bprintf(
		buffer[:],
		"raster-odin: %s%s%s: %s: %s\n",
		color,
		LEVEL_NAMES[level],
		plain,
		AREA_NAMES[area],
		text,
	)
	if !l.holding || level == .Fatal {
		os.write(l.console, transmute([]u8)line)
		return
	}
	if l.held_length + len(line) > len(l.held) {
		l.held_lost += 1
		return
	}
	l.held_length += copy(l.held[l.held_length:], line)
}

@(private)
release :: proc(l: ^Logger) {
	l.holding = false
	if l.held_length > 0 {
		os.write(l.console, l.held[:l.held_length])
	}
	if l.held_lost > 0 {
		fmt.fprintfln(
			l.console,
			"raster-odin: %d more lines are only in the log file",
			l.held_lost,
		)
	}
	l.held_length, l.held_lost = 0, 0
}

@(private = "file")
write_file :: proc(
	l: ^Logger,
	level: Level,
	area: Area,
	text: string,
	loc: runtime.Source_Code_Location,
) {
	buffer: [LINE_BYTES]u8 = ---
	builder := strings.builder_from_bytes(buffer[:])
	fmt.sbprintf(&builder, "%12.6f ", time.duration_seconds(time.tick_since(l.started)))
	pad(&builder, LEVEL_MARKS[level], 8)
	pad(&builder, AREA_NAMES[area], 12)
	name := string(thread_name[:thread_name_length])

	pad(&builder, name if name != "" else "main", 13)
	fmt.sbprintf(&builder, "%6d  ", intrinsics.atomic_load_explicit(&frame, .Relaxed))
	strings.write_string(&builder, text)
	file := loc.file_path[strings.last_index_byte(loc.file_path, '/') + 1:]
	fmt.sbprintf(&builder, " [%s:%d %s]\n", file, loc.line, loc.procedure)
	// In one piece and at once, so that a crash loses nothing.
	written, err := os.write(l.handle, buffer[:strings.builder_len(builder)])
	if err != nil {
		forget_crash_file(l.handle)
		os.close(l.handle)
		l.handle = nil
		write_console(l, .Warning, .App, "the log file cannot be written any more")
		return
	}

	l.written += written
	if l.written >= l.limit && !l.full {
		l.full = true
		NOTE :: "the file is full: only info and above from here on"
		write_file(l, .Warning, .App, NOTE, #location())
	}
}

// Writes `text` and spaces up to `width` letters, at least one.
@(private = "file")
pad :: proc(builder: ^strings.Builder, text: string, width: int) {
	strings.write_string(builder, text)
	for _ in 0 ..< max(width - len(text), 1) {
		strings.write_byte(builder, ' ')
	}
}
