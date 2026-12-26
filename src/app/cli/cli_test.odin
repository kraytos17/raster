package cli

import "core:testing"
import "src:term/cells"

// Each switch turns on its own option and nothing else.
@(test)
test_switches_set_only_their_own_option :: proc(t: ^testing.T) {
	Case :: struct {
		flag:  string,
		apply: proc(options: ^Options),
	}
	cases := []Case {
		{"--fixed-resolution", proc(o: ^Options) { o.fixed_size = true }},
		{"--no-antialias", proc(o: ^Options) { o.no_antialias = true }},
		{"--hard-shadows", proc(o: ^Options) { o.hard_shadows = true }},
		{"--supersample", proc(o: ^Options) { o.supersample = true }},
		// The terminal has no window to size.
		{
			"--terminal",
			proc(o: ^Options) {
				o.term_mode = true
				o.width, o.height = WIDTH, HEIGHT
			},
		},
		{"--", proc(o: ^Options) {  }},
	}
	plain, plain_ok := parse({})
	testing.expect(t, plain_ok, "no arguments parse")
	for c in cases {
		want := plain
		c.apply(&want)
		got, ok := parse({c.flag})
		testing.expectf(t, ok && got == want, "%s: got %v", c.flag, got)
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
		},
	)
	testing.expect(t, ok, "parses")
	testing.expect_value(t, [2]int{options.width, options.height}, [2]int{1920, 1080})
	testing.expect_value(t, options.frame_limit, 3)
	testing.expect_value(t, options.fps, 0)
	testing.expect_value(t, options.gltf_path, "a.glb")
	testing.expect_value(t, options.variant_arg, "Beach")
	testing.expect_value(t, options.term_protocol, "sixel")

	// A value that looks like a flag is still a value.
	options, ok = parse({"--", "--gltf", "--terminal"})
	testing.expect(t, ok, "separator and value parse")
	testing.expect_value(t, options.gltf_path, "--terminal")
	testing.expect(t, !options.term_mode, "a value is not also a flag")
}

@(test)
test_glyph_names_select_the_mode :: proc(t: ^testing.T) {
	Case :: struct {
		name: string,
		want: cells.Mode,
	}
	for c in ([]Case{{"quad", .Quadrant}, {"half", .Half}, {"braille", .Braille}}) {
		options, ok := parse({"--glyphs", c.name})
		testing.expectf(t, ok && options.glyphs == c.want, "%s: got %v", c.name, options.glyphs)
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
		{"--demo"},
	}
	for args in rejected {
		_, ok := parse(args)
		testing.expectf(t, !ok, "%v is rejected", args)
	}
}

@(test)
test_window_has_its_own_default_size_unless_sized :: proc(t: ^testing.T) {
	options, ok := parse({})
	testing.expect(t, ok, "no arguments parse")
	want := [2]int{WINDOW_WIDTH, WINDOW_HEIGHT}
	testing.expect_value(t, [2]int{options.width, options.height}, want)

	for args in ([][]string{{"--size", "800x600"}, {"--terminal", "--size", "800x600"}}) {
		sized, sized_ok := parse(args)
		testing.expect(t, sized_ok, "size parses")
		testing.expectf(t, [2]int{sized.width, sized.height} == {800, 600}, "%v", args)
	}
}

@(test)
test_term_protocol_env_is_checked_where_used :: proc(t: ^testing.T) {
	typo :: proc(name: string) -> (string, bool) { return "kity", true }
	valid :: proc(name: string) -> (string, bool) { return "sixel", true }
	empty :: proc(name: string) -> (string, bool) { return "", true }
	unset :: proc(name: string) -> (string, bool) { return "", false }
	terminal := Options {
		term_mode = true,
	}

	testing.expect(t, !check_term_protocol_env(terminal, typo), "a typo is rejected")
	testing.expect(t, check_term_protocol_env(terminal, valid), "a protocol is accepted")
	testing.expect(t, check_term_protocol_env(terminal, empty), "empty counts as unset")
	testing.expect(t, check_term_protocol_env(terminal, unset), "unset is fine")
	testing.expect(t, check_term_protocol_env({}, typo), "the window does not use it")
	terminal.term_protocol = "kitty"
	testing.expect(t, check_term_protocol_env(terminal, typo), "the flag overrides it")
}
