#+build !linux
package main

import "core:fmt"

@(private)
terminal_check :: proc(model: string) -> bool {
	fmt.eprintln("tools: terminal-check needs a Linux pty")
	return false
}
