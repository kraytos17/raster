package main

import "core:fmt"
import "core:os"
import "core:strings"
import sysinfo "core:sys/info"
import "core:time"
import "src:app/cli"
import "src:app/tty"
import "src:app/window"
import "src:logs"
import "src:tiled"

// The variables that change what the program does. No others are logged: they can hold
// anything.
@(private = "file", rodata)
VARIABLES := [?]string {
	"RASTER_WORKERS",
	"RASTER_TERM_PROTOCOL",
	"SDL_VIDEODRIVER",
	"SDL_VIDEO_DRIVER",
	"SDL_RENDER_DRIVER",
	"XDG_SESSION_TYPE",
	"XDG_CURRENT_DESKTOP",
	"TERM",
	"TERM_PROGRAM",
	"TMUX",
	"LANG",
	"LC_ALL",
}

// What a report of a problem has to say first: the program, the machine and how it was
// started.
@(private)
log_start :: proc() {
	arguments := strings.join(os.args[1:], " ", context.temp_allocator)
	logs.info(.App, "raster-odin started: %s", arguments if arguments != "" else "no arguments")
	logs.info(
		.App,
		"built %s for %s, %v, by Odin %s",
		build_time(),
		ODIN_MICROARCH_STRING,
		ODIN_OPTIMIZATION_MODE,
		ODIN_VERSION,
	)

	system, _ := sysinfo.os_version(context.temp_allocator)
	cores, threads, _ := sysinfo.cpu_core_count()
	memory, free_memory, _, _, _ := sysinfo.ram_stats()
	logs.info(
		.App,
		"%s, on %s with %d cores and %d threads, %d of %d MB memory free",
		system.full,
		sysinfo.cpu_name(),
		cores,
		threads,
		free_memory >> 20,
		memory >> 20,
	)

	directory, _ := os.get_working_directory(context.temp_allocator)
	logs.info(
		.App,
		"working directory %q, process %d, log file %q",
		directory,
		os.get_pid(),
		logs.path(),
	)
	for name in VARIABLES {
		if value, found := cli.os_env(name); found {
			logs.debug(.App, "%s=%s", name, value)
		}
	}
	if !os.is_dir("assets") {
		logs.warn(.App, "assets/ is not in the working directory: run from the repository root")
	}
}

@(private = "file")
build_time :: proc() -> string {
	path, path_err := os.get_executable_path(context.temp_allocator)
	if path_err != nil {
		return "at an unknown time"
	}

	built, built_err := os.modification_time_by_path(path)
	if built_err != nil {
		return "at an unknown time"
	}

	year, month, day := time.date(built)
	hour, minute, _ := time.clock(built)
	return fmt.tprintf("%04d-%02d-%02d %02d:%02d UTC", year, int(month), day, hour, minute)
}

main :: proc() {
	options, args_ok := cli.parse(os.args[1:])
	if !args_ok || !cli.check_term_protocol_env(options, cli.os_env) {
		os.exit(1)
	}

	config, config_ok := cli.log_config(options, cli.os_env)
	if !config_ok {
		os.exit(1)
	}

	logs.init(config)
	context.assertion_failure_proc = logs.failed_assertion
	log_start()
	ok := run(options)
	logs.shutdown(ok)
	if !ok {
		os.exit(1)
	}
}

// Loads the scene and runs a loop. False, with the reason logged, when either failed.
// A procedure of its own so that the deferred teardown runs before the process exits.
@(private = "file")
run :: proc(options: cli.Options) -> bool {
	tile_renderer: tiled.Renderer
	if !tiled.renderer_init(&tile_renderer, 0) {
		logs.error(.App, "the renderer could not start its threads")
		return false
	}

	defer tiled.renderer_destroy(&tile_renderer)
	switch mode in options.mode {
	case cli.Window_Mode:
		return window.run(options, &tile_renderer)
	case cli.Terminal_Mode:
		return tty.run(options, mode, &tile_renderer)
	}
	return false
}
