package main

import "core:os"
import "src:app/cli"
import "src:app/tty"
import "src:app/window"
import "src:logs"
import "src:tiled"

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
