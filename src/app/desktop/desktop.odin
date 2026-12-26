// What the windowed modes share: process setup before SDL and the window icon.
package desktop

import "core:strings"
import "vendor:sdl3"

// The smallest window the overlay is laid out for.
MIN_WIDTH :: 480
MIN_HEIGHT :: 360

// Call before sdl3.Init, and before any other SDL call: SDL reads the
// environment once.
prepare :: proc() {
	repair_locale()
	// Only names the window for the desktop; nothing depends on it.
	_ = sdl3.SetAppMetadata("raster-odin", "1.0", "io.github.kraytos17.raster")
}

// `value` with a UTF-8 codeset when it names a locale without any. The X11
// locale tables read such a name as a legacy 8-bit one, which libxkbcommon then
// fails to find: `en_IN` becomes `en_IN.UTF-8`.
utf8_locale :: proc(
	value: string,
	allocator := context.temp_allocator,
) -> (
	fixed: string,
	changed: bool,
) {
	if value == "" || value == "C" || value == "POSIX" || strings.contains_rune(value, '.') {
		return value, false
	}

	at := strings.index_byte(value, '@')
	if at < 0 {
		at = len(value)
	}
	return strings.concatenate({value[:at], ".UTF-8", value[at:]}, allocator), true
}

@(private = "file")
ICON_SIZE :: 64

// A red, green and blue triangle: the renderer's first picture.
set_icon :: proc(window: ^sdl3.Window) {
	MARGIN :: 4
	a := [2]f32{ICON_SIZE / 2, MARGIN}
	b := [2]f32{MARGIN, ICON_SIZE - MARGIN}
	c := [2]f32{ICON_SIZE - MARGIN, ICON_SIZE - MARGIN}
	edge :: proc(from, to, point: [2]f32) -> f32 {
		along, across := to - from, point - from
		return along.x * across.y - along.y * across.x
	}

	area := edge(a, b, c)
	pixels: [ICON_SIZE * ICON_SIZE]u32
	for &pixel, i in pixels {
		point := [2]f32{f32(i % ICON_SIZE) + 0.5, f32(i / ICON_SIZE) + 0.5}
		weights := [3]f32{edge(b, c, point), edge(c, a, point), edge(a, b, point)} / area
		if min(weights.x, weights.y, weights.z) < 0 {
			continue
		}

		// Brightened so the middle does not turn muddy.
		color := weights / max(weights.x, weights.y, weights.z) * 255
		pixel = 0xFF000000 | u32(color.r) << 16 | u32(color.g) << 8 | u32(color.b)
	}

	surface := sdl3.CreateSurfaceFrom(
		ICON_SIZE,
		ICON_SIZE,
		.ARGB8888,
		&pixels,
		ICON_SIZE * size_of(u32),
	)
	if surface == nil {
		return
	}

	defer sdl3.DestroySurface(surface)
	// Fails on compositors without the icon protocol; the window works anyway.
	_ = sdl3.SetWindowIcon(window, surface)
}
