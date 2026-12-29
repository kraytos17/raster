package manifest

import "core:strings"

trim_line :: proc(text: string) -> string {
	return strings.trim(text, " \t\r\n")
}

// The key and value of one descriptor line: the key runs to the first space
// or tab, the value is the trimmed rest. Ok is false without a separator.
next_entry :: proc(line: string) -> (key, value: string, ok: bool) {
	separator := strings.index_any(line, " \t")
	if separator < 0 {
		return "", "", false
	}
	return line[:separator], trim_line(line[separator + 1:]), true
}

has_space :: proc(text: string) -> bool {
	return strings.index_any(text, " \t") >= 0
}

// Next non-empty, comment-stripped line from `rest` (advanced in place), or
// ok=false at end of input.
next_line :: proc(rest: ^string) -> (line: string, ok: bool) {
	for raw, more := strings.split_lines_iterator(rest); more; raw, more = strings.split_lines_iterator(rest) {
		line = trim_line(raw)
		if comment := strings.index_byte(line, '#'); comment >= 0 {
			line = trim_line(line[:comment])
		}
		if len(line) > 0 {
			return line, true
		}
	}
	return "", false
}
