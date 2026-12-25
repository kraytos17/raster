package pbr

import "core:strings"

// Line reading shared by the .rmat, OBJ and IBL manifest parsers.

trim_text_line :: proc(text: string) -> string {
	return strings.trim(text, " \t\r\n")
}

// Next non-empty, comment-stripped line from `rest` (advanced in place), or
// ok=false at end of input.
next_text_line :: proc(rest: ^string) -> (line: string, ok: bool) {
	for len(rest^) > 0 {
		newline := strings.index_byte(rest^, '\n')
		line_raw := rest^ if newline < 0 else rest^[:newline]
		rest^ = "" if newline < 0 else rest^[newline + 1:]
		line = trim_text_line(line_raw)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		if comment := strings.index_byte(line, '#'); comment >= 0 {
			line = trim_text_line(line[:comment])
		}
		if len(line) == 0 {
			continue
		}
		return line, true
	}
	return "", false
}
