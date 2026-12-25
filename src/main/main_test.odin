package main

import "core:testing"

@(test)
test_size_option :: proc(t: ^testing.T) {
	options, ok := parse_cli_args({"--size", "1920x1080", "--fixed-resolution"})
	testing.expect(t, ok, "valid size")
	testing.expect_value(t, [2]int{options.width, options.height}, [2]int{1920, 1080})
	testing.expect(t, options.fixed_size, "fixed resolution set")

	defaults, defaults_ok := parse_cli_args({})
	testing.expect(t, defaults_ok, "defaults parse")
	testing.expect_value(t, [2]int{defaults.width, defaults.height}, [2]int{WIDTH, HEIGHT})
	testing.expect(t, !defaults.fixed_size, "scaling on by default")

	malformed := []string{"", "640", "640x", "x480", "640x480x2", "31x480", "640x8193", "-640x480"}
	for arg in malformed {
		_, malformed_ok := parse_cli_args({"--size", arg})
		testing.expectf(t, !malformed_ok, "%q must be rejected", arg)
	}
	_, missing_ok := parse_cli_args({"--size"})
	testing.expect(t, !missing_ok, "missing value")
}

@(test)
test_quality_options :: proc(t: ^testing.T) {
	options, ok := parse_cli_args({"--no-antialias"})
	testing.expect(t, ok, "flag parses")
	testing.expect(t, options.no_antialias, "flag turns smoothing off")
	testing.expect(t, !options.hard_shadows, "flags are independent")

	options, ok = parse_cli_args({"--hard-shadows"})
	testing.expect(t, ok, "flag parses")
	testing.expect(t, options.hard_shadows, "flag turns filtering off")

	defaults, defaults_ok := parse_cli_args({})
	testing.expect(t, defaults_ok, "defaults parse")
	testing.expect(t, !defaults.no_antialias, "smoothing on by default")
	testing.expect(t, !defaults.hard_shadows, "filtering on by default")
}

@(test)
test_frames_flag_needs_a_count :: proc(t: ^testing.T) {
	options, ok := parse_cli_args({"--frames", "3"})
	testing.expect(t, ok, "count parses")
	testing.expect_value(t, options.frame_limit, 3)

	for args in ([][]string{{"--frames"}, {"--frames", "x"}, {"--frames", "-1"}}) {
		_, bad_ok := parse_cli_args(args)
		testing.expectf(t, !bad_ok, "%v is rejected", args)
	}
}

@(test)
test_unknown_arguments_are_rejected :: proc(t: ^testing.T) {
	rejected := [][]string {
		{"--termnal"},
		{"scene.glb"},
		{"--frames", "1", "extra"},
		{"--term-protocol"},
		{"--term-protocol", "kity"},
		{"--term-protocol", ""},
	}
	for args in rejected {
		_, ok := parse_cli_args(args)
		testing.expectf(t, !ok, "%v is rejected", args)
	}

	for protocol in ([]string{"kitty", "iterm2", "sixel", "unicode"}) {
		options, ok := parse_cli_args({"--term-protocol", protocol})
		testing.expectf(t, ok && options.term_protocol == protocol, "%s parses", protocol)
	}

	// The separator `just` passes through, and a value that looks like a flag.
	options, ok := parse_cli_args({"--", "--gltf", "--terminal"})
	testing.expect(t, ok, "separator and value parse")
	testing.expect_value(t, options.gltf_path, "--terminal")
	testing.expect(t, !options.term_mode, "a value is not also a flag")
}

@(test)
test_term_protocol_env_is_checked_where_used :: proc(t: ^testing.T) {
	typo :: proc(name: string) -> (string, bool) {return "kity", true}
	empty :: proc(name: string) -> (string, bool) {return "", true}
	terminal := Cli_Options{term_mode = true}

	testing.expect(t, !check_term_protocol_env(terminal, typo), "a typo is rejected")
	testing.expect(t, check_term_protocol_env(terminal, empty), "empty counts as unset")
	testing.expect(t, check_term_protocol_env({}, typo), "the window does not use it")
	terminal.term_protocol = "kitty"
	testing.expect(t, check_term_protocol_env(terminal, typo), "the flag overrides it")
}

@(test)
test_demo_flag :: proc(t: ^testing.T) {
	options, ok := parse_cli_args({"--demo"})
	testing.expect(t, ok && options.demo, "flag parses")
	testing.expect_value(t, options.width, DEMO_WIDTH)

	sized, sized_ok := parse_cli_args({"--demo", "--size", "800x600"})
	testing.expect(t, sized_ok, "size parses")
	testing.expect_value(t, sized.width, 800)

	_, terminal_ok := parse_cli_args({"--demo", "--terminal"})
	testing.expect(t, !terminal_ok, "the demo needs a window")
}

@(test)
test_resolve_variant_arg :: proc(t: ^testing.T) {
	names := []string{"Alpha", "Beta"}

	index, result := resolve_variant_arg("", names)
	testing.expect_value(t, index, -1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant_arg("0", names)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant_arg("1", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant_arg("2", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	_, result = resolve_variant_arg("-1", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	index, result = resolve_variant_arg("Beta", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant_arg("Nope", names)
	testing.expect_value(t, result, Variant_Resolve.Unknown_Name)

	_, result = resolve_variant_arg("0", nil)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)
}

@(test)
test_supersample_flag_is_off_by_default :: proc(t: ^testing.T) {
	options, ok := parse_cli_args({"--supersample"})
	testing.expect(t, ok, "arguments parse")
	testing.expect(t, options.supersample, "flag turns supersampling on")
	defaults, _ := parse_cli_args({})
	testing.expect(t, !defaults.supersample, "off by default")
}
