package input_fuzz

import common "../common"
import "core:time"
import "src:term/input"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

target :: proc(data: []byte) {
	whole_parser: input.Parser
	whole: [dynamic]input.Key
	input.feed(&whole_parser, data, &whole)
	now := time.tick_now()
	input.tick(&whole_parser, &whole, now)
	input.tick(&whole_parser, &whole, now)
	defer {
		delete(whole)
	}
	for split_at in ([3]int{1, len(data) / 2, len(data)}) {
		if split_at <= 0 || split_at >= len(data) {
			continue
		}

		parser: input.Parser
		keys: [dynamic]input.Key
		input.feed(&parser, data[:split_at], &keys)
		input.feed(&parser, data[split_at:], &keys)
		same :=
			len(keys) == len(whole) &&
			parser.enhanced == whole_parser.enhanced &&
			parser.held == whole_parser.held
		if same {
			for key, i in keys {
				if key != whole[i] {
					same = false
				}
			}
		}

		common.require(same, "keys depend on how the reads were split")
		delete(keys)
	}
}
