package desktop

import "core:testing"

@(test)
test_utf8_locale_adds_a_codeset_only_where_one_is_missing :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"en_IN", "en_IN.UTF-8"},
		{"de_DE@euro", "de_DE.UTF-8@euro"},
		{"en_US.UTF-8", "en_US.UTF-8"},
		{"en_IN.ISO8859-15", "en_IN.ISO8859-15"},
		{"C", "C"},
		{"POSIX", "POSIX"},
		{"", ""},
	}
	for c in cases {
		fixed, changed := utf8_locale(c[0])
		testing.expectf(t, fixed == c[1], "%q became %q, want %q", c[0], fixed, c[1])
		testing.expect_value(t, changed, c[0] != c[1])
	}
}
