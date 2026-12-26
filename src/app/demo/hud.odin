package demo

// The overlay drawn over the rendered frame with SDL's built-in 8x8 font, in
// units of `scale` window pixels.

import "core:c"
import "core:fmt"
import "vendor:sdl3"

@(private = "file")
GLYPH :: 8

@(private = "file")
LINE :: 12

@(private = "file")
PAD :: 7

@(private = "file")
MARGIN :: 8

@(private = "file")
FADE_NS :: 450_000_000

@(private = "file")
Color :: [4]u8

@(private = "file")
TEXT :: Color{232, 234, 240, 255}

@(private = "file")
DIM :: Color{148, 154, 170, 255}

@(private = "file")
ACCENT :: Color{110, 231, 210, 255}

@(private = "file")
PANEL :: Color{10, 12, 16, 184}

@(private = "file")
Line :: struct {
	text:  string,
	color: Color,
}

@(private = "file")
HELP := [][2]string {
	{"drag / right drag", "orbit / pan"},
	{"wheel, up, down", "zoom"},
	{"left, right", "previous / next model"},
	{"drop a .glb", "open it"},
	{"1 - 7", "views: final, clay, albedo, normals,"},
	{"", "roughness+metal, wireframe, depth"},
	{"B / G", "backdrop / floor"},
	{"[ ]", "turn the sun"},
	{"K / E", "soft shadows / environment light"},
	{"A / X", "anti-aliasing / supersampling"},
	{"space, tab", "pause / next animation"},
	{"V", "material variant"},
	{"T / R", "turntable / reset view"},
	{"P", "save a screenshot"},
	{"F / U", "fullscreen / hide overlay"},
	{"H, esc", "close help, quit"},
}

@(private = "file")
fill :: proc(renderer: ^sdl3.Renderer, x, y, w, h: f32, color: Color) {
	sdl3.SetRenderDrawColor(renderer, color.r, color.g, color.b, color.a)
	rect := sdl3.FRect{x, y, w, h}
	sdl3.RenderFillRect(renderer, &rect)
}

@(private = "file")
text :: proc(renderer: ^sdl3.Renderer, x, y: f32, value: string, color: Color) {
	cstr := fmt.ctprintf("%s", value)
	sdl3.SetRenderDrawColor(renderer, 0, 0, 0, 160)
	sdl3.RenderDebugText(renderer, x + 1, y + 1, cstr)
	sdl3.SetRenderDrawColor(renderer, color.r, color.g, color.b, color.a)
	sdl3.RenderDebugText(renderer, x, y, cstr)
}

@(private = "file")
panel_width :: proc(lines: []Line) -> f32 {
	longest := 0
	for line in lines {
		longest = max(longest, len(line.text))
	}
	return f32(longest * GLYPH + 2 * PAD)
}

// A panel of lines with an accent bar, its top left corner at x, y.
@(private = "file")
panel :: proc(renderer: ^sdl3.Renderer, x, y: f32, lines: []Line) {
	width := panel_width(lines)
	height := f32(len(lines) * LINE + 2 * PAD - (LINE - GLYPH))
	fill(renderer, x, y, width, height, PANEL)
	fill(renderer, x, y, 2, height, ACCENT)
	for line, i in lines {
		text(renderer, x + PAD, y + PAD + f32(i * LINE), line.text, line.color)
	}
}

// 15452 as "15,452".
@(private = "file")
grouped :: proc(value: int) -> string {
	if value < 1000 {
		return fmt.tprintf("%d", value)
	}
	return fmt.tprintf("%s,%03d", grouped(value / 1000), value % 1000)
}

@(private = "file")
draw_status :: proc(d: ^State, width: f32) {
	info := [dynamic]Line{}
	info.allocator = context.temp_allocator
	append(&info, Line{"RASTER  software renderer", ACCENT})
	if len(d.models) > 0 {
		name := model_name(d.models[d.index])
		append(&info, Line{fmt.tprintf("%s  %d/%d", name, d.index + 1, len(d.models)), TEXT})
	}
	append(
		&info,
		Line {
			fmt.tprintf(
				"%s %s, %d %s",
				grouped(d.model.triangles),
				"triangle" if d.model.triangles == 1 else "triangles",
				d.model.draws,
				"mesh" if d.model.draws == 1 else "meshes",
			),
			DIM,
		},
	)
	if d.anim_count > 0 {
		state := "paused" if d.settings.paused else "playing"
		append(
			&info,
			Line{fmt.tprintf("animation %d/%d %s", d.anim_index + 1, d.anim_count, state), DIM},
		)
	}

	panel(d.renderer, MARGIN, MARGIN, info[:])
	smoothing := "raw"
	if d.supersampled {
		smoothing = "4x ssaa"
	} else if d.settings.antialias {
		smoothing = "aa"
	}

	// The cost of a resting frame is not a frame rate: it is drawn once.
	speed := "CPU only, no GPU"
	if moving_ms := d.history[(d.history_next + HISTORY_FRAMES - 1) % HISTORY_FRAMES]; d.moving {
		speed = fmt.tprintf("%.0f fps  %.1f ms, CPU only", 1000 / max(moving_ms, 1), moving_ms)
	} else if d.frame_ms > 0 {
		speed = fmt.tprintf("still, drawn in %.0f ms", d.frame_ms)
	}
	stats := [3]Line {
		{VIEW_NAMES[d.settings.view], ACCENT},
		{fmt.tprintf("%dx%d %s", d.texture_size.x, d.texture_size.y, smoothing), TEXT},
		{speed, DIM},
	}
	panel(d.renderer, width - panel_width(stats[:]) - MARGIN, MARGIN, stats[:])
}

// Cost of recent moving frames, with a line at 60 per second.
@(private = "file")
draw_graph :: proc(d: ^State, x, bottom: f32) {
	HEIGHT :: 34
	RANGE_MS :: 50
	fill(d.renderer, x, bottom - HEIGHT - 4, HISTORY_FRAMES + 8, HEIGHT + 4, PANEL)
	for i in 0 ..< HISTORY_FRAMES {
		ms := d.history[(d.history_next + i) % HISTORY_FRAMES]
		if ms <= 0 {
			continue
		}

		bar := max(1, min(ms / RANGE_MS, 1) * HEIGHT)
		color := ACCENT
		if ms > 33.4 {
			color = {255, 120, 110, 255}
		} else if ms > 16.7 {
			color = {255, 205, 110, 255}
		}
		fill(d.renderer, x + 4 + f32(i), bottom - 2 - bar, 1, bar, color)
	}

	mark := bottom - 2 - f32(16.7) / RANGE_MS * HEIGHT
	fill(d.renderer, x + 4, mark, HISTORY_FRAMES, 1, {255, 255, 255, 60})
}

@(private = "file")
draw_help :: proc(d: ^State, width, height: f32) {
	KEY_COLUMN :: 18
	w := f32((KEY_COLUMN + 38) * GLYPH + 2 * PAD)
	h := f32(len(HELP) * LINE + 2 * PAD + LINE + 4)
	x, y := max(0, (width - w) / 2), max(0, (height - h) / 2)
	fill(d.renderer, 0, 0, width, height, {0, 0, 0, 120})
	fill(d.renderer, x, y, w, h, {14, 16, 22, 236})
	fill(d.renderer, x, y, w, 2, ACCENT)
	text(d.renderer, x + PAD, y + PAD + 2, "CONTROLS", ACCENT)
	for row, i in HELP {
		line := y + PAD + LINE + 6 + f32(i * LINE)
		text(d.renderer, x + PAD, line, row[0], TEXT)
		text(d.renderer, x + PAD + KEY_COLUMN * GLYPH, line, row[1], DIM)
	}
}

@(private)
draw_overlay :: proc(d: ^State) {
	window_w, window_h: c.int
	if !sdl3.GetRenderOutputSize(d.renderer, &window_w, &window_h) {
		return
	}

	scale := f32(clamp(int(window_h) / 360, 1, 4))
	width, height := f32(window_w) / scale, f32(window_h) / scale
	sdl3.SetRenderDrawBlendMode(d.renderer, sdl3.BLENDMODE_BLEND)
	sdl3.SetRenderScale(d.renderer, scale, scale)
	defer sdl3.SetRenderScale(d.renderer, 1, 1)

	// A new model fades in from the background.
	age := sdl3.GetTicksNS() - d.loaded_ns
	if d.loaded_ns != 0 && age < FADE_NS {
		alpha := u8(255 * (1 - f64(age) / FADE_NS))
		fill(d.renderer, 0, 0, width, height, {14, 16, 20, alpha})
		// The frame has to keep being presented until the fade ends.
	}
	if d.settings.overlay {
		draw_status(d, width)
		draw_graph(d, MARGIN, height - MARGIN)
		hint := [1]Line{{"H help   arrows model   1-7 views", DIM}}
		x := width - panel_width(hint[:]) - MARGIN
		if x > HISTORY_FRAMES + 3 * MARGIN {
			panel(d.renderer, x, height - MARGIN - (GLYPH + 2 * PAD), hint[:])
		}
	}
	if d.toast_length > 0 && d.now_ns < d.toast_until {
		toast := [1]Line{{string(d.toast[:d.toast_length]), TEXT}}
		panel(d.renderer, max(0, (width - panel_width(toast[:])) / 2), height - 64, toast[:])
	}
	if d.settings.help {
		draw_help(d, width, height)
	}
}
