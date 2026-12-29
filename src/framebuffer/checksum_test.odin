package framebuffer

import "core:testing"

@(test)
test_checksum_is_stable_and_ordered :: proc(t: ^testing.T) {
	testing.expect_value(t, checksum(nil), u64(0))
	testing.expect_value(t, checksum({1, 2}), u64(0x0000_0100_0000_01B5))
	testing.expect(t, checksum({1, 2}) != checksum({2, 1}), "order")
}
