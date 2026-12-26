package main

import "core:slice"
import "core:testing"

@(test)
test_parse_count_is_strict :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		value: int,
		ok:    bool,
	}
	cases := []Case {
		{"0", 0, true},
		{"640", 640, true},
		{"9223372036854775807", max(int), true},
		{"9223372036854775808", 0, false},
		{"92233720368547758070", 0, false},
		{"", 0, false},
		{"-1", 0, false},
		{"+1", 0, false},
		{" 1", 0, false},
		{"12a", 0, false},
	}
	for c in cases {
		value, ok := parse_count(c.text)
		testing.expectf(t, value == c.value && ok == c.ok, "%q: got %d, %v", c.text, value, ok)
	}
}

// Checksums are compared between builds: the value is pinned, and order counts.
@(test)
test_framebuffer_checksum_is_stable :: proc(t: ^testing.T) {
	testing.expect_value(t, checksum_framebuffer(nil), u64(0))
	testing.expect_value(t, checksum_framebuffer({1, 2}), u64(0x0000_0100_0000_01B5))
	testing.expect(t, checksum_framebuffer({1, 2}) != checksum_framebuffer({2, 1}), "order")
}

@(test)
test_heap_churn_is_deterministic_per_seed :: proc(t: ^testing.T) {
	first, first_bytes := make_heap_churn(1)
	defer heap_churn_destroy(&first)
	second, second_bytes := make_heap_churn(1)
	defer heap_churn_destroy(&second)
	different, different_bytes := make_heap_churn(2)
	defer heap_churn_destroy(&different)

	testing.expect_value(t, len(second), len(first))
	live, mismatched := 0, 0
	for block, i in first {
		mismatched += 0 if slice.equal(block, second[i]) else 1
		live += len(block)
	}
	testing.expect_value(t, mismatched, 0)
	testing.expect_value(t, first_bytes, live)
	testing.expect_value(t, second_bytes, first_bytes)
	testing.expect(t, different_bytes != first_bytes, "seed changes the churn")
}

// The two layouts walk the same chain, so their timings compare like with like.
@(test)
test_heap_chains_give_the_same_checksum_in_both_layouts :: proc(t: ^testing.T) {
	compact := make_compact_heap_chain(3, 10)
	defer delete(compact)
	scattered := make_scattered_heap_chain(3, 10)
	defer {
		for node in scattered {
			free(node)
		}
		delete(scattered)
	}

	// Each node folded in once per repetition, in chain order.
	expected: u64
	for _ in 0 ..< 2 {
		for node in compact {
			expected = expected * 0x100000001B3 + node.payload
		}
	}
	testing.expect(t, compact[0].payload != compact[1].payload, "distinct payloads")
	testing.expect_value(t, scan_heap_chain_compact(compact, 2), expected)
	testing.expect_value(t, scan_heap_chain_scattered(scattered, 2), expected)
	testing.expect_value(t, scan_heap_chain_compact(compact[:0], 2), u64(0))
	testing.expect_value(t, scan_heap_chain_scattered(nil, 2), u64(0))
}
