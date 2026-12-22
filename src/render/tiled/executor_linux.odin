#+build linux
package tiled

import sys "core:sys/linux"

// CPUs visible to this process, from the affinity mask. Zero on failure,
// which drops the caller to serial rendering.
linux_hardware_concurrency :: proc() -> int {
	mask: [16]u64 // 1024 CPUs, matching CPU_SETSIZE
	_, errno := sys.sched_getaffinity(0, size_of(mask), &mask)
	if errno != .NONE {
		return 0
	}

	count := 0
	for word in mask {
		remaining := word
		for remaining != 0 {
			count += int(remaining & 1)
			remaining >>= 1
		}
	}
	return count
}
