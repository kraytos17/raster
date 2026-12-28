// What the program tells about itself: to the terminal, to a file for each run and to
// the window. Safe from any thread. Nothing is logged before `init`, so tests and
// libraries stay quiet.
package logs

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sync"

Level :: enum u8 {
	Trace, // every frame, pass or texture
	Debug, // the reason behind the levels above, and numbers once a second or once a load
	Info, // what a person would tell about the run
	Warning, // it goes on, but something is worse than it should be
	Error, // something asked for did not happen
	Fatal, // the program ends now
	Off, // as the least level: nothing
}

// What a message is about.
Area :: enum u8 {
	App,
	Window,
	Input,
	Load,
	Gltf,
	Image,
	Material,
	Environment,
	Mesh,
	Lod,
	Render,
	Shadow,
	Scaler,
	Terminal,
	Machine,
	Sdl,
}

Config :: struct {
	console, file: Filter,
	path:          string, // of the file; "" for a new one in the state directory
}

// One message as the window shows it.
Record :: struct {
	seconds: f64, // since the start
	frame:   int,
	number:  int, // of the record, from 1
	level:   Level,
	area:    Area,
	length:  int, // of the text
	text:    [480]u8,
}

@(private)
global: Logger

// The least level anyone wants, by area. Only read once other threads run.
@(private)
lowest: Filter = {
	.App         = .Off,
	.Window      = .Off,
	.Input       = .Off,
	.Load        = .Off,
	.Gltf        = .Off,
	.Image       = .Off,
	.Material    = .Off,
	.Environment = .Off,
	.Mesh        = .Off,
	.Lod         = .Off,
	.Render      = .Off,
	.Shadow      = .Off,
	.Scaler      = .Off,
	.Terminal    = .Off,
	.Machine     = .Off,
	.Sdl         = .Off,
}

@(private)
frame: int // atomic

@(private, thread_local)
thread_name: [16]u8

@(private, thread_local)
thread_name_length: int

// Call once, before other threads start.
init :: proc(config: Config) {
	directory := ""
	if config.path == "" {
		if base, err := os.user_state_dir(context.temp_allocator); err == nil {
			directory = fmt.tprintf("%s/raster-odin/logs", base)
		}
	}

	start(&global, config, directory)
	for &level, area in lowest {
		// The window shows Info and above whatever the others want.
		level = min(config.console[area], config.file[area], Level.Info)
	}
	install_crash_handler(global.handle)
}

// Call after the other threads ended.
shutdown :: proc(ok: bool) {
	stop(&global, ok)
	lowest = everything(.Off)
}

// The file of this run, "" for none.
path :: proc() -> string {
	return global.path
}

// Names the calling thread in its messages; a number above 0 is added.
name_thread :: proc(name: string, number := 0) {
	if number > 0 {
		thread_name_length = len(fmt.bprintf(thread_name[:], "%s %d", name, number))
	} else {
		thread_name_length = copy(thread_name[:], name)
	}
}

// The frame that messages belong to from now on, 0 for none.
set_frame :: proc(number: int) {
	intrinsics.atomic_store_explicit(&frame, number, .Relaxed)
}

// Keeps messages for the terminal back, as it is being drawn on.
hold_console :: proc() {
	sync.guard(&global.mutex)
	global.holding = true
}

// Prints what was kept back.
release_console :: proc() {
	sync.guard(&global.mutex)
	release(&global)
}

trace :: #force_inline proc(area: Area, format: string, args: ..any, loc := #caller_location) {
	if lowest[area] <= .Trace {
		emit(&global, .Trace, area, format, args, loc)
	}
}

debug :: #force_inline proc(area: Area, format: string, args: ..any, loc := #caller_location) {
	if lowest[area] <= .Debug {
		emit(&global, .Debug, area, format, args, loc)
	}
}

info :: #force_inline proc(area: Area, format: string, args: ..any, loc := #caller_location) {
	if lowest[area] <= .Info {
		emit(&global, .Info, area, format, args, loc)
	}
}

warn :: #force_inline proc(area: Area, format: string, args: ..any, loc := #caller_location) {
	if lowest[area] <= .Warning {
		emit(&global, .Warning, area, format, args, loc)
	}
}

error :: #force_inline proc(area: Area, format: string, args: ..any, loc := #caller_location) {
	if lowest[area] <= .Error {
		emit(&global, .Error, area, format, args, loc)
	}
}

// Whether a message would go anywhere, to spare gathering what it says.
wanted :: #force_inline proc(level: Level, area: Area) -> bool {
	return level >= lowest[area]
}

// Copies the latest records at Info or above, oldest first.
recent :: proc(out: []Record) -> int {
	return latest(&global, out)
}

// How many records there have been.
count :: proc() -> int {
	sync.guard(&global.mutex)
	return global.count
}

// The last warning or error and the number of its record, 0 for none. The text is cut
// to fit `buffer`.
latest_alert :: proc(buffer: []u8) -> (number: int, text: string) {
	sync.guard(&global.mutex)
	alert := &global.alert
	kept := whole_runes(alert.text[:alert.length], len(buffer))
	copy(buffer, alert.text[:kept])
	return alert.number, string(buffer[:kept])
}

// For context.assertion_failure_proc.
failed_assertion :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	if lowest[.App] <= .Fatal {
		emit(&global, .Fatal, .App, "%s: %s", {prefix, message}, loc)
	}
	runtime.default_assertion_failure_proc(prefix, message, loc)
}
