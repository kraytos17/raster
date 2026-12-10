#+build linux
package render

import sys "core:sys/linux"

// CPUs visible to this process, from the affinity mask. Zero on failure,
// which drops the caller to serial rendering.
linux_hardware_concurrency :: proc() -> int {
	mask: [16]u64 // 1024 CPUs, matching CPU_SETSIZE
	ret, _ := sys.sched_getaffinity(0, size_of(mask), &mask)
	if ret != 0 {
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

// Best-effort pin of the calling worker thread to one CPU, round-robin.
pin_worker_to_cpu :: proc(worker_index: int) {
	cpus := linux_hardware_concurrency()
	if cpus <= 0 {
		return
	}

	mask: [16]u64
	cpu := uint(worker_index % cpus)
	mask[cpu / 64] |= u64(1) << (cpu % 64)
	_, _ = sys.sched_setaffinity(0, size_of(mask), &mask)
}
