package bench

import "core:testing"

@(test)
test_heap_node_is_32_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Heap_Node), 32)
}

@(test)
test_heap_churn_is_deterministic_per_seed :: proc(t: ^testing.T) {
	first, first_bytes := make_heap_churn(1)
	defer heap_churn_destroy(&first)
	second, second_bytes := make_heap_churn(1)
	defer heap_churn_destroy(&second)
	testing.expect_value(t, len(first), HEAP_CHURN_BLOCKS + HEAP_CHURN_BLOCKS / 2)
	testing.expect_value(t, second_bytes, first_bytes)
	different, different_bytes := make_heap_churn(2)
	defer heap_churn_destroy(&different)
	testing.expect(t, different_bytes != first_bytes, "seed changes the churn pattern")
}

@(test)
test_scan_compact_chain_recurrence :: proc(t: ^testing.T) {
	nodes := make([]Heap_Node, 3)
	defer delete(nodes)
	payloads := [3]u64{10, 20, 30}
	for index in 0 ..< 3 {
		nodes[index].payload = payloads[index]
		nodes[index].next = &nodes[index + 1] if index + 1 < 3 else nil
	}
	expected: u64
	for _ in 0 ..< 2 {
		for payload in payloads {
			expected = expected * 0x100000001B3 + payload
		}
	}
	testing.expect_value(t, scan_heap_chain_compact(nodes, 2), expected)
	testing.expect_value(t, scan_heap_chain_compact(nodes[:0], 2), u64(0))
	testing.expect_value(
		t,
		scan_heap_chain_scattered(make([dynamic]^Heap_Node, 0), 2),
		u64(0),
	)
}
