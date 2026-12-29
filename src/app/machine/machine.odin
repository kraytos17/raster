// How the processor is doing: what makes a frame rate drop without the program
// having changed anything.
package machine

// -1 for what the system does not tell.
Reading :: struct {
	mhz:          Maybe(int), // mean of all CPUs
	celsius:      Maybe(int), // of the processor package
	throttled_ms: Maybe(int), // since the computer started, how long heat has slowed it down
}
