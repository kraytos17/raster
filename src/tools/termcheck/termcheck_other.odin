#+build !linux
package termcheck

import "core:fmt"


run :: proc(model: string) -> bool {
	fmt.eprintln("tools: terminal-check needs a Linux pty")
	return false
}
