#+build linux
package executor

import "base:intrinsics"
import sys "core:sys/linux"

// How far below ordinary threads those that give way are, of 19.
@(private = "file")
NICENESS :: 5

@(private)
linux_give_way :: proc() {
	// Zero is the calling thread, not its process.
	_ = sys.setpriority(.PROCESS, 0, NICENESS)
}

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
		count += int(intrinsics.count_ones(word))
	}
	return count
}
