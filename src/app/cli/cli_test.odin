package cli

import "core:testing"
import "src:logs"
import "src:term/caps"
import "src:term/cells"

// Each switch turns on its own option and nothing else.
@(test)
test_switches_set_only_their_own_option :: proc(t: ^testing.T) {
	Case :: struct {
		args:  []string,
		apply: proc(options: ^Options),
	}
	terminal := proc(o: ^Options) {o.mode = Terminal_Mode {
			glyphs = .Quadrant,
			fps    = DEFAULT_FPS,
		}}
	cases := []Case {
		{{"--fixed-resolution"}, proc(o: ^Options) { o.fixed_size = true }},
		{{"--no-antialias"}, proc(o: ^Options) { o.no_antialias = true }},
		{{"--hard-shadows"}, proc(o: ^Options) { o.hard_shadows = true }},
		{{"--supersample"}, proc(o: ^Options) {  }},
		{{"--terminal", "--supersample"}, proc(o: ^Options) {
				o.mode = Terminal_Mode {
					glyphs      = .Quadrant,
					fps         = DEFAULT_FPS,
					supersample = true,
				}
			}},
		// The terminal has no window to size.
		{{"--terminal"}, terminal},
		{{"--"}, proc(o: ^Options) {  }},
	}
	plain, plain_ok := parse({})
	testing.expect(t, plain_ok, "no arguments parse")
	for c in cases {
		want := plain
		c.apply(&want)
		got, ok := parse(c.args)
		testing.expectf(t, ok && got == want, "%v: got %v", c.args, got)
	}
}

@(test)
test_valued_options_take_the_next_argument :: proc(t: ^testing.T) {
	options, ok := parse(
		{
			"--size",
			"1920x1080",
			"--frames",
			"3",
			"--fps",
			"0",
			"--gltf",
			"a.glb",
			"--variant",
			"Beach",
			"--term-protocol",
			"sixel",
			"--log",
			"render=trace",
			"--log-file",
			"off",
			"--log-path",
			"run.log",
		},
	)
	testing.expect(t, ok, "parses")
	testing.expect_value(t, options.mode.(Window_Mode).size.?, [2]int{1920, 1080})
	testing.expect_value(t, options.frame_limit, 3)
	testing.expect_value(t, options.gltf_path, "a.glb")
	testing.expect_value(t, options.variant_arg, "Beach")
	testing.expect_value(t, options.log_console, "render=trace")
	testing.expect_value(t, options.log_file, "off")
	testing.expect_value(t, options.log_path, "run.log")

	terminal, term_ok := parse({"--terminal", "--fps", "0", "--term-protocol", "sixel"})
	testing.expect(t, term_ok, "terminal parses")
	testing.expect_value(t, terminal.mode.(Terminal_Mode).fps, 0)
	testing.expect_value(t, terminal.mode.(Terminal_Mode).protocol.?, caps.Protocol.Sixel)

	// A value that looks like a flag is still a value.
	options, ok = parse({"--", "--gltf", "--terminal"})
	testing.expect(t, ok, "separator and value parse")
	testing.expect_value(t, options.gltf_path, "--terminal")
	_, is_terminal := options.mode.(Terminal_Mode)
	testing.expect(t, !is_terminal, "a value is not also a flag")
}

@(test)
test_glyph_names_select_the_mode :: proc(t: ^testing.T) {
	Case :: struct {
		name: string,
		want: cells.Mode,
	}
	for c in ([]Case{{"quad", .Quadrant}, {"half", .Half}, {"braille", .Braille}}) {
		options, ok := parse({"--terminal", "--glyphs", c.name})
		testing.expectf(
			t,
			ok && options.mode.(Terminal_Mode).glyphs == c.want,
			"%s: got %v",
			c.name,
			options.mode,
		)
	}
}

@(test)
test_size_limits_are_inclusive :: proc(t: ^testing.T) {
	for arg in ([]string{"32x32", "8192x8192", "32x8192"}) {
		_, ok := parse({"--size", arg})
		testing.expectf(t, ok, "%q must be accepted", arg)
	}
}

// Every usage error fails the whole command line.
@(test)
test_bad_command_lines_are_rejected :: proc(t: ^testing.T) {
	rejected := [][]string {
		{"--termnal"},
		{"scene.glb"},
		{"--frames", "1", "extra"},
		{"--size"},
		{"--size", ""},
		{"--size", "640"},
		{"--size", "640x"},
		{"--size", "x480"},
		{"--size", "640x480x2"},
		{"--size", "31x480"},
		{"--size", "640x31"},
		{"--size", "8193x480"},
		{"--size", "640x8193"},
		{"--size", "-640x480"},
		{"--frames"},
		{"--frames", "x"},
		{"--frames", "-1"},
		{"--fps"},
		{"--fps", "fast"},
		{"--fps", "-1"},
		{"--gltf"},
		{"--variant"},
		{"--glyphs"},
		{"--glyphs", "sextant"},
		{"--term-protocol"},
		{"--term-protocol", "kity"},
		{"--term-protocol", ""},
		{"--log"},
		{"--log", "loud"},
		{"--log-file", ""},
		{"--log-file", "info,debug"},
		{"--log-path"},
		{"--log-path", ""},
		{"--demo"},
	}
	for args in rejected {
		_, ok := parse(args)
		testing.expectf(t, !ok, "%v is rejected", args)
	}
}

@(test)
test_logging_is_set_by_options_then_variables :: proc(t: ^testing.T) {
	unset :: proc(name: string) -> (string, bool) { return "", false }
	set :: proc(name: string) -> (string, bool) {
		switch name {
		case "RASTER_LOG":
			return "error", true
		case "RASTER_LOG_FILE":
			return "info", true
		}
		return "from variable", true
	}
	typo :: proc(name: string) -> (string, bool) { return "loud", name == "RASTER_LOG_FILE" }

	config, ok := log_config({}, unset)
	testing.expect(t, ok && config.console == logs.everything(.Warning), "the terminal")
	testing.expect(t, config.file == logs.everything(.Debug) && config.path == "", "the file")

	config, ok = log_config({log_console = "render=trace"}, unset)
	testing.expect(t, ok, "an area alone")
	testing.expect_value(t, config.console[.Render], logs.Level.Trace)
	testing.expect_value(t, config.console[.Gltf], logs.Level.Warning)
	testing.expect_value(t, config.file[.Render], logs.Level.Trace)
	testing.expect_value(t, config.file[.Gltf], logs.Level.Debug)

	config, ok = log_config({}, set)
	testing.expect(t, ok && config.console == logs.everything(.Error), "RASTER_LOG")
	testing.expect(t, config.file == logs.everything(.Info), "RASTER_LOG_FILE")
	testing.expect_value(t, config.path, "from variable")

	options := Options {
		log_console = "trace",
		log_file    = "off",
		log_path    = "from option",
	}
	config, ok = log_config(options, set)
	testing.expect(t, ok && config.console == logs.everything(.Trace), "--log goes first")
	testing.expect(t, config.file == logs.everything(.Off), "--log-file stays as given")
	testing.expect_value(t, config.path, "from option")

	_, ok = log_config({}, typo)
	testing.expect(t, !ok, "a typo is rejected")
	_, ok = log_config({log_file = "info"}, typo)
	testing.expect(t, ok, "the option overrides it")
}

@(test)
test_window_has_its_own_default_size_unless_sized :: proc(t: ^testing.T) {
	options, ok := parse({})
	testing.expect(t, ok, "no arguments parse")
	testing.expect(t, options.mode.(Window_Mode).size == nil, "the window size is the default")

	sized, sized_ok := parse({"--size", "800x600"})
	testing.expect(t, sized_ok, "size parses")
	testing.expect_value(t, sized.mode.(Window_Mode).size.?, [2]int{800, 600})

	terminal, term_ok := parse({"--terminal", "--size", "800x600"})
	testing.expect(t, term_ok, "terminal with a size parses")
	_, is_window := terminal.mode.(Window_Mode)
	testing.expect(t, !is_window, "the terminal has no window to size")
}

@(test)
test_term_protocol_env_is_checked_where_used :: proc(t: ^testing.T) {
	typo :: proc(name: string) -> (string, bool) { return "kity", true }
	valid :: proc(name: string) -> (string, bool) { return "sixel", true }
	empty :: proc(name: string) -> (string, bool) { return "", true }
	unset :: proc(name: string) -> (string, bool) { return "", false }
	terminal := Options {
		mode = Terminal_Mode{glyphs = .Quadrant, fps = DEFAULT_FPS},
	}

	testing.expect(t, !check_term_protocol_env(terminal, typo), "a typo is rejected")
	testing.expect(t, check_term_protocol_env(terminal, valid), "a protocol is accepted")
	testing.expect(t, check_term_protocol_env(terminal, empty), "empty counts as unset")
	testing.expect(t, check_term_protocol_env(terminal, unset), "unset is fine")
	testing.expect(t, check_term_protocol_env({}, typo), "the window does not use it")
	terminal.mode = Terminal_Mode {
		glyphs   = .Quadrant,
		protocol = .Kitty,
		fps      = DEFAULT_FPS,
	}
	testing.expect(t, check_term_protocol_env(terminal, typo), "the flag overrides it")
}
