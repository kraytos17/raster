package presenter

import "core:strings"
import "core:testing"

@(private = "file", thread_local)
test_env: map[string]string

@(private = "file")
table_lookup :: proc(name: string) -> (string, bool) {
	value, ok := test_env[name]
	return value, ok
}

@(private = "file")
set_test_env :: proc(pairs: [][2]string) {
	test_env = make(map[string]string, len(pairs))
	for pair in pairs {
		test_env[pair[0]] = pair[1]
	}
}

@(private = "file")
clear_test_env :: proc() {
	delete(test_env)
	test_env = nil
}

@(test)
test_term_protocol_resolution :: proc(t: ^testing.T) {
	Case :: struct {
		env:      [][2]string,
		protocol: Term_Protocol,
		forced:   bool,
	}
	cases := []Case {
		{[][2]string{{"RASTER_TERM_PROTOCOL", "kitty"}}, .Kitty, true},
		{[][2]string{{"RASTER_TERM_PROTOCOL", "iterm2"}}, .ITerm2, true},
		{[][2]string{{"RASTER_TERM_PROTOCOL", "sixel"}}, .Sixel, true},
		{[][2]string{{"RASTER_TERM_PROTOCOL", "unicode"}}, .Unicode, true},
		{[][2]string{{"RASTER_TERM_PROTOCOL", "auto"}}, .Unicode, false},
		{[][2]string{{"RASTER_TERM_PROTOCOL", "bogus"}}, .Unicode, false},
		{
			[][2]string{{"RASTER_TERM_PROTOCOL", "unicode"}, {"TERM_PROGRAM", "WezTerm"}},
			.Unicode,
			true,
		},
		{[][2]string{{"TERM_PROGRAM", "iTerm.app"}}, .ITerm2, false},
		{[][2]string{{"TERM_PROGRAM", "vscode"}}, .ITerm2, false},
		{[][2]string{{"TERM_PROGRAM", "WezTerm"}}, .Kitty, false},
		{[][2]string{{"TERM_PROGRAM", "ghostty"}}, .Kitty, false},
		{[][2]string{{"TERM_PROGRAM", "kitty"}}, .Kitty, false},
		{[][2]string{{"TERM_PROGRAM", "Contour"}}, .Kitty, false},
		{[][2]string{{"TERM_PROGRAM", "Rio"}}, .Kitty, false},
		{[][2]string{{"TERM_PROGRAM", "Apple_Terminal"}}, .Unicode, false},
		{[][2]string{{"TERM", "xterm-kitty"}}, .Kitty, false},
		{[][2]string{{"TERM", "xterm-ghostty"}}, .Kitty, false},
		{[][2]string{{"TERM", "wezterm"}}, .Kitty, false},
		{[][2]string{{"TERM", "xterm-iterm"}}, .ITerm2, false},
		{[][2]string{{"TERM", "mlterm-sixel"}}, .Sixel, false},
		{[][2]string{{"TERM", "xterm-256color"}}, .Unicode, false},
		{nil, .Unicode, false},
	}
	for c in cases {
		set_test_env(c.env)
		protocol, forced := term_protocol_from_env(table_lookup)
		testing.expect_value(t, protocol, c.protocol)
		testing.expect_value(t, forced, c.forced)
		clear_test_env()
	}
}

@(test)
test_term_sync_supported :: proc(t: ^testing.T) {
	positives := [][][2]string {
		{{"TERM_PROGRAM", "WezTerm"}},
		{{"TERM_PROGRAM", "ghostty"}},
		{{"TERM_PROGRAM", "kitty"}},
		{{"TERM_PROGRAM", "iTerm.app"}},
		{{"TERM", "xterm-kitty"}},
		{{"TERM", "wezterm"}},
	}
	for env in positives {
		set_test_env(env)
		testing.expect(t, term_sync_supported(table_lookup), "sync supported")
		clear_test_env()
	}
	negatives := [][][2]string {
		{{"TERM_PROGRAM", "Apple_Terminal"}},
		{{"TERM", "xterm-256color"}},
		nil,
	}
	for env in negatives {
		set_test_env(env)
		testing.expect(t, !term_sync_supported(table_lookup), "sync unsupported")
		clear_test_env()
	}
}

@(test)
test_tmux_wrap_doubles_escapes :: proc(t: ^testing.T) {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	strings.write_string(&builder, "pre")
	start := len(strings.to_string(builder))
	strings.write_string(&builder, "\x1b_Gabc\x1b\\")
	tmux_wrap(&builder, start)
	testing.expect_value(
		t,
		strings.to_string(builder),
		"pre\x1bPtmux;\x1b\x1b_Gabc\x1b\x1b\\\x1b\\",
	)
}
