package document

import "core:testing"

@(test)
test_oversized_draco_buffers_do_not_fit :: proc(t: ^testing.T) {
	testing.expect(t, draco_buffer_fits(MAX_DRACO_BYTES / 16, 16))
	testing.expect(t, !draco_buffer_fits(MAX_DRACO_BYTES / 16 + 1, 16))
	testing.expect(t, !draco_buffer_fits(max(int), 4))
}
