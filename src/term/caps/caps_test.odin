package caps

import "core:strings"
import "core:testing"

// `from_env` takes a plain proc, so the variables it sees live in a thread local.
@(private = "file", thread_local)
test_env: [][2]string

@(private = "file")
table_lookup :: proc(name: string) -> (string, bool) {
	for pair in test_env {
		if pair[0] == name {
			return pair[1], true
		}
	}
	return "", false
}

@(test)
test_protocol_is_resolved_from_override_then_program_then_term :: proc(t: ^testing.T) {
	Case :: struct {
		env:      [][2]string,
		protocol: Protocol,
		forced:   bool,
	}
	cases := []Case {
		{{{"RASTER_TERM_PROTOCOL", "kitty"}}, .Kitty, true},
		{{{"RASTER_TERM_PROTOCOL", "iterm2"}}, .ITerm2, true},
		{{{"RASTER_TERM_PROTOCOL", "sixel"}}, .Sixel, true},
		{{{"RASTER_TERM_PROTOCOL", "unicode"}, {"TERM_PROGRAM", "WezTerm"}}, .Unicode, true},
		// Not a protocol: detection goes on.
		{{{"RASTER_TERM_PROTOCOL", "auto"}, {"TERM_PROGRAM", "WezTerm"}}, .Kitty, false},
		{{{"RASTER_TERM_PROTOCOL", "bogus"}, {"TERM", "xterm-kitty"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "iTerm.app"}}, .ITerm2, false},
		{{{"TERM_PROGRAM", "vscode"}}, .ITerm2, false},
		{{{"TERM_PROGRAM", "WezTerm"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "ghostty"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "kitty"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "Contour"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "Rio"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "iTerm.app"}, {"TERM", "xterm-kitty"}}, .ITerm2, false},
		{{{"TERM_PROGRAM", "tmux"}, {"TERM", "xterm-kitty"}}, .Kitty, false},
		{{{"TERM_PROGRAM", "Apple_Terminal"}}, .Unicode, false},
		{{{"TERM", "xterm-kitty"}}, .Kitty, false},
		{{{"TERM", "xterm-ghostty"}}, .Kitty, false},
		{{{"TERM", "wezterm"}}, .Kitty, false},
		{{{"TERM", "xterm-iterm"}}, .ITerm2, false},
		{{{"TERM", "xterm-sixel"}}, .Sixel, false},
		{{{"TERM", "mlterm"}}, .Sixel, false},
		{{{"TERM", "xterm-256color"}}, .Unicode, false},
		{nil, .Unicode, false},
	}
	for c in cases {
		test_env = c.env
		protocol, forced := from_env(table_lookup)
		testing.expectf(
			t,
			protocol == c.protocol && forced == c.forced,
			"%v: got %v forced %v",
			c.env,
			protocol,
			forced,
		)
	}
}

@(test)
test_synchronized_output_is_used_only_on_terminals_known_to_honor_it :: proc(t: ^testing.T) {
	Case :: struct {
		env:  [][2]string,
		want: bool,
	}
	cases := []Case {
		{{{"TERM_PROGRAM", "WezTerm"}}, true},
		{{{"TERM_PROGRAM", "ghostty"}}, true},
		{{{"TERM_PROGRAM", "kitty"}}, true},
		{{{"TERM_PROGRAM", "iTerm.app"}}, true},
		{{{"TERM", "xterm-kitty"}}, true},
		{{{"TERM", "xterm-ghostty"}}, true},
		{{{"TERM", "wezterm"}}, true},
		{{{"TERM_PROGRAM", "vscode"}}, false},
		{{{"TERM_PROGRAM", "Apple_Terminal"}}, false},
		{{{"TERM", "xterm-256color"}}, false},
		{nil, false},
	}
	for c in cases {
		test_env = c.env
		got := sync_supported(table_lookup)
		testing.expectf(t, got == c.want, "%v: got %v", c.env, got)
	}
}

@(test)
test_tmux_wrap_doubles_escapes_only_after_start :: proc(t: ^testing.T) {
	Case :: struct {
		before, segment, want: string,
	}
	cases := []Case {
		{"\x1b[H", "\x1b_Gabc\x1b\\", "\x1b[H\x1bPtmux;\x1b\x1b_Gabc\x1b\x1b\\\x1b\\"},
		{"", "abc", "\x1bPtmux;abc\x1b\\"},
		{"pre", "", "pre\x1bPtmux;\x1b\\"},
	}
	for c in cases {
		builder := strings.builder_make()
		defer strings.builder_destroy(&builder)
		strings.write_string(&builder, c.before)
		strings.write_string(&builder, c.segment)
		tmux_wrap(&builder, len(c.before))
		testing.expect_value(t, strings.to_string(builder), c.want)
	}
}
