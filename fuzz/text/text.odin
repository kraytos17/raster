package text_fuzz

import common "../common"
import "core:strings"
import "src:app/cli"
import prefs "src:app/window/prefs"
import "src:catalogue"
import "src:logs"
import "src:term/caps"
import "src:term/kitty"
import "src:tools/decode"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

cap_names: [8]string
cap_values: [8]string
cap_count: int

cap_lookup :: proc(name: string) -> (string, bool) {
	for i in 0 ..< cap_count {
		if cap_names[i] == name {
			return cap_values[i], true
		}
	}
	return "", false
}

target :: proc(data: []byte) {
	if len(data) == 0 {
		return
	}

	text := string(data[1:])
	switch data[0] % 8 {
	case 0:
		_, _ = logs.parse_filter(text, .Warning)
	case 1:
		list, _ := catalogue.parse(strings.clone(text))
		catalogue.destroy(&list)
	case 2:
		list, ok := catalogue.parse_panoramas(text)
		if ok {
			for entry in list.entries {
				common.require(entry.exposure > 0, "panorama exposure is positive")
				common.require(entry.height >= 0, "panorama height is non-negative")
			}
		}
		delete(list.entries)
	case 3:
		first := prefs.parse(text)
		written := prefs.text(first)
		second := prefs.parse(written)
		common.require(prefs.text(second) == written, "preferences round trip is stable")
	case 4:
		screen := decode.parse(text)
		decode.screen_destroy(&screen)
	case 5:
		args := strings.split(text, "\x00", context.temp_allocator)
		options, ok := cli.parse(args)
		_ = options
		_ = ok
	case 6:
		ids := [9]string{"1", "7", "42", "OK", "c", "", "99", "x", "1;2"}
		_ = kitty.read_reply(data[1:], ids[data[0] % 9])
	case:
		cap_count = 0
		names := [8]string {
			"TERM",
			"TERM_PROGRAM",
			"TMUX",
			"RASTER_TERM_PROTOCOL",
			"TERM_SESSION_ID",
			"WT_SESSION",
			"SESSIONNAME",
			"FOO",
		}
		for &name in cap_names {
			_ = &name
		}
		for i in 0 ..< 8 {
			cap_names[i] = names[i]
			cap_values[i] = ""
		}
		// Values are single letters drawn from the input, so a few recognised
		// words appear only when the fuzzer builds them.
		words := [8]string {
			"",
			"kitty",
			"ghostty",
			"wezterm",
			"xterm-256color",
			"screen",
			"tmux",
			"linux",
		}
		for i in 0 ..< 8 {
			cap_values[i] = words[(data[0] + byte(i)) % 8]
		}

		cap_count = 8
		_ = caps.detect(nil, cap_lookup)
	}
}
