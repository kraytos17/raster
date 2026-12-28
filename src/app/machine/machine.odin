// How the processor is doing: what makes a frame rate drop without the program
// having changed anything.
package machine

// -1 for what the system does not tell.
Reading :: struct {
	mhz:          int, // mean of all CPUs
	celsius:      int, // of the processor package
	throttled_ms: int, // since the computer started, how long heat has slowed it down
}

UNKNOWN :: Reading{-1, -1, -1}
