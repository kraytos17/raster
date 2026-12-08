package main

import "core:fmt"
import "vendor:sdl3"

main :: proc() {
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintln("sdl3.Init failed:", sdl3.GetError())
		return
	}

	defer sdl3.Quit()
	window: ^sdl3.Window
	renderer: ^sdl3.Renderer
	if !sdl3.CreateWindowAndRenderer("raster-odin", 640, 480, {}, &window, &renderer) {
		fmt.eprintln("window/renderer creation failed:", sdl3.GetError())
		return
	}

	defer sdl3.DestroyWindow(window)
	defer sdl3.DestroyRenderer(renderer)
	sdl3.SetRenderDrawColor(renderer, 0x10, 0x10, 0x18, 0xFF)
	for _ in 0 ..< 60 {
		event: sdl3.Event
		for sdl3.PollEvent(&event) {  }
		sdl3.RenderClear(renderer)
		sdl3.RenderPresent(renderer)
	}
	fmt.println("raster-odin: presented 60 frames")
}
