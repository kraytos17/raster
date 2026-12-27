package window

// The overlay drawn over the rendered frame, in window pixels. Metrics are for
// a display scale of 1.

import "core:c"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "src:catalogue"
import "vendor:sdl3"

@(private = "file")
MARGIN :: 14

@(private = "file")
PAD :: 12

@(private = "file")
RADIUS :: 10

@(private = "file")
LINE_GAP :: 4

@(private = "file")
PLOT_WIDTH :: 196

@(private = "file")
PLOT_HEIGHT :: 44

// Room right of the plot for the frame rate marks.
@(private = "file")
PLOT_LABELS :: 22

@(private = "file")
GRAPH_WIDTH :: PAD + PLOT_WIDTH + PLOT_LABELS + PAD / 2

@(private = "file")
GRAPH_HEIGHT :: 92

@(private = "file")
RANGE_FPS :: 75

@(private = "file")
TOAST_BOTTOM :: 120

@(private = "file")
FADE_NS :: 450_000_000

// Longer model names are cut, so that the two top cards cannot meet.
@(private = "file")
NAME_RUNES :: 28

// The least window width, at a scale of 1, that has room for a note on the model.
@(private = "file")
NOTE_WIDTH :: 900

@(private = "file")
TEXT :: Color{236, 238, 244, 255}

@(private = "file")
DIM :: Color{150, 158, 176, 255}

@(private = "file")
ACCENT :: Color{110, 231, 210, 255}

@(private = "file")
WARN :: Color{255, 205, 110, 255}

@(private = "file")
BAD :: Color{255, 120, 110, 255}

@(private = "file")
PANEL :: Color{12, 14, 20, 205}

@(private = "file")
Line :: struct {
	text:  string,
	role:  Role,
	color: Color,
}

@(private = "file")
Hud :: struct {
	renderer:      ^sdl3.Renderer,
	fonts:         ^Fonts,
	scale:         f32,
	width, height: f32,
}

@(private = "file")
Help_Section :: struct {
	name: string,
	rows: [][2]string,
}

// Every control there is.
@(private = "file")
HELP := []Help_Section {
	{
		"Camera",
		{
			{"left drag", "orbit"},
			{"right drag", "pan, middle drag too"},
			{"wheel, ↑ ↓", "zoom"},
			{"R", "reset the view"},
			{"T", "turntable on / off"},
			{"C", "free camera on / off"},
			{"  mouse", "look around"},
			{"  W A S D", "fly"},
			{"  Q  E", "fly down / up"},
		},
	},
	{
		"Model",
		{
			{"← →", "previous / next model"},
			{"drop .glb", "open a model, .gltf too"},
			{"space", "pause the animation"},
			{"tab", "next animation"},
			{"V", "next material variant"},
		},
	},
	{
		"Panorama and pictures",
		{
			{"N", "next panorama"},
			{"drop .hdr", "stand in a panorama"},
			{"- =", "exposure down / up"},
			{"drop .png", "picture on the model"},
			{"I", "picture as a panorama"},
			{"backspace", "remove either"},
		},
	},
	{
		"Light and scene",
		{
			{"[ ]", "turn the sun"},
			{", .", "lower / raise the sun"},
			{"K", "soft / hard shadows"},
			{"E", "environment light"},
			{"B", "studio, sky or night"},
			{"G", "floor on / off"},
		},
	},
	{
		"View",
		{
			{"1", "final render"},
			{"2", "clay, lighting only"},
			{"3", "albedo"},
			{"4", "normals"},
			{"5", "roughness and metal"},
			{"6", "wireframe"},
			{"7", "depth"},
		},
	},
	{
		"Quality",
		{
			{"M", "lower quality, more fps"},
			{"A", "anti-aliasing"},
			{"X", "supersampling at rest"},
			{"O", "ambient occlusion"},
			{"L", "bloom"},
		},
	},
	{
		"Window",
		{
			{"P", "save a screenshot"},
			{"F, F11", "fullscreen"},
			{"U", "overlay on / off"},
			{"H, F1", "this help"},
			{"esc", "back, then quit"},
		},
	},
}

@(private = "file")
card :: proc(hud: ^Hud, x, y, w, h: f32) {
	rounded_rect(hud.renderer, x, y, w, h, RADIUS * hud.scale, PANEL)
}

@(private = "file")
lines_size :: proc(hud: ^Hud, lines: []Line) -> (size: [2]f32) {
	for line, i in lines {
		extent := text_size(hud.fonts, line.role, line.text)
		size.x = max(size.x, extent.x)
		size.y += extent.y + (LINE_GAP * hud.scale if i > 0 else 0)
	}
	return size + 2 * PAD * hud.scale
}

// A card of lines with its top left corner at x, y.
@(private = "file")
panel :: proc(hud: ^Hud, x, y: f32, lines: []Line) {
	size := lines_size(hud, lines)
	card(hud, x, y, size.x, size.y)
	line_y := y + PAD * hud.scale
	for line in lines {
		draw_text(hud.fonts, line.role, x + PAD * hud.scale, line_y, line.text, line.color)
		line_y += text_size(hud.fonts, line.role, line.text).y + LINE_GAP * hud.scale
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
shortened :: proc(name: string) -> string {
	if utf8.rune_count_in_string(name) <= NAME_RUNES {
		return name
	}
	return fmt.tprintf("%s…", name[:utf8.rune_offset(name, NAME_RUNES - 1)])
}

@(private = "file")
draw_model_card :: proc(hud: ^Hud, d: ^State) {
	lines := make([dynamic]Line, context.temp_allocator)
	append(&lines, Line{shortened(model_name(d.models[d.index])), .Title, TEXT})
	append(
		&lines,
		Line {
			fmt.tprintf(
				"%s %s · %d %s",
				grouped(d.model.triangles),
				"triangle" if d.model.triangles == 1 else "triangles",
				d.model.draws,
				"mesh" if d.model.draws == 1 else "meshes",
			),
			.Body,
			DIM,
		},
	)
	if d.anim_count > 0 {
		state := "paused" if d.settings.paused else "playing"
		text := fmt.tprintf("animation %d/%d · %s", d.anim_index + 1, d.anim_count, state)
		append(&lines, Line{text, .Body, DIM})
	}

	counter := fmt.tprintf("%d / %d", d.index + 1, len(d.models))
	entry, listed := catalogue.find(&d.catalogue, model_name(d.models[d.index]))
	if listed {
		// Longer than a name, so only where the two top cards cannot meet.
		if hud.width >= NOTE_WIDTH * hud.scale {
			note, _ := strings.remove_all(entry.note, "`", context.temp_allocator)
			append(&lines, Line{note, .Small, TEXT})
		}

		counter = fmt.tprintf("%s · %s", counter, d.catalogue.sections[entry.section].title)
	}

	append(&lines, Line{counter, .Small, DIM})
	panel(hud, MARGIN * hud.scale, MARGIN * hud.scale, lines[:])
}

@(private = "file")
draw_render_card :: proc(hud: ^Hud, d: ^State) {
	refined := d.refined_ns != 0 && d.leaving_ns == 0
	shown := d.refined_size if refined else d.texture_size
	size := fmt.tprintf("%d×%d", shown.x, shown.y)
	if d.scaler.fixed != 0 {
		size = fmt.tprintf("%s · %.0f%%", size, d.scaler.fixed * 100)
	}
	if refined && d.settings.supersample {
		size = fmt.tprintf("%s · %d× SSAA", size, d.refine.count)
	} else if !refined && d.supersampled {
		size = fmt.tprintf("%s · 4× SSAA", size)
	} else if d.settings.antialias {
		size = fmt.tprintf("%s · AA", size)
	}
	if d.settings.occlusion {
		size = fmt.tprintf("%s · AO", size)
	}
	if d.settings.bloom {
		size = fmt.tprintf("%s · bloom", size)
	}

	lines := [3]Line {
		{VIEW_NAMES[d.settings.view], .Title, ACCENT},
		{size, .Body, TEXT},
		{"CPU only, no GPU", .Small, DIM},
	}

	x := hud.width - lines_size(hud, lines[:]).x - MARGIN * hud.scale
	panel(hud, x, MARGIN * hud.scale, lines[:])
}

@(private = "file")
cost_color :: proc(ms: f32) -> Color {
	// A little under each mark still counts: frames paced by the display
	// land either side of it.
	switch {
	case ms > 1000.0 / 28:
		return BAD
	case ms > 1000.0 / 55:
		return WARN
	}
	return ACCENT
}

// The rate while the view moves, or what the resting frame cost, over a plot of
// the rate of recent moving frames: taller is faster, with marks at 30 and 60.
@(private = "file")
draw_graph :: proc(hud: ^Hud, d: ^State) {
	s := hud.scale
	x, y := MARGIN * s, hud.height - (MARGIN + GRAPH_HEIGHT) * s
	card(hud, x, y, GRAPH_WIDTH * s, GRAPH_HEIGHT * s)

	// A view that has stopped has no frame rate, only what its last frame cost.
	title, detail := "still", fmt.tprintf("%.0f ms", d.frame_ms)
	if d.moving {
		ms := d.history[(d.history_next + HISTORY_FRAMES - 1) % HISTORY_FRAMES]
		title, detail = fmt.tprintf("%.0f fps", 1000 / max(ms, 1)), fmt.tprintf("%.1f ms", ms)
	}

	title_size := text_size(hud.fonts, .Title, title)
	draw_text(hud.fonts, .Title, x + PAD * s, y + 8 * s, title, TEXT)
	detail_size := text_size(hud.fonts, .Small, detail)
	detail_x := x + (PAD + PLOT_WIDTH) * s - detail_size.x
	draw_text(hud.fonts, .Small, detail_x, y + 8 * s + title_size.y - detail_size.y, detail, DIM)

	left, bottom := x + PAD * s, y + (GRAPH_HEIGHT - PAD) * s
	bar_width := PLOT_WIDTH * s / HISTORY_FRAMES
	for i in 0 ..< HISTORY_FRAMES {
		ms := d.history[(d.history_next + i) % HISTORY_FRAMES]
		if ms <= 0 {
			continue
		}

		bar := max(1, min(1000 / ms / RANGE_FPS, 1) * PLOT_HEIGHT * s)
		fill(hud.renderer, left + f32(i) * bar_width, bottom - bar, bar_width, bar, cost_color(ms))
	}
	for mark in ([2]struct {
			fps:   f32,
			label: string,
		}{{60, "60"}, {30, "30"}}) {
		line := bottom - mark.fps / RANGE_FPS * PLOT_HEIGHT * s
		fill(hud.renderer, left, line, PLOT_WIDTH * s, max(1, s), {255, 255, 255, 70})
		height := text_size(hud.fonts, .Small, mark.label).y
		label_x := left + (PLOT_WIDTH + 5) * s
		draw_text(hud.fonts, .Small, label_x, line - height / 2, mark.label, DIM)
	}
}

@(private = "file")
draw_hint :: proc(hud: ^Hud, flying: bool) {
	parts := [8]Line {
		{"H", .Small, ACCENT},
		{" help   ", .Small, DIM},
		{"← →", .Small, ACCENT},
		{" model   ", .Small, DIM},
		{"C", .Small, ACCENT},
		{" fly   ", .Small, DIM},
		{"M", .Small, ACCENT},
		{" speed", .Small, DIM},
	}
	if flying {
		parts = {
			{"WASD Q E", .Small, ACCENT},
			{" move   ", .Small, DIM},
			{"mouse", .Small, ACCENT},
			{" look   ", .Small, DIM},
			{"C / esc", .Small, ACCENT},
			{" orbit   ", .Small, DIM},
			{"M", .Small, ACCENT},
			{" speed", .Small, DIM},
		}
	}

	s := hud.scale
	size: [2]f32
	for part in parts {
		extent := text_size(hud.fonts, part.role, part.text)
		size.x += extent.x
		size.y = max(size.y, extent.y)
	}

	size += 2 * PAD * s
	x := hud.width - size.x - MARGIN * s
	if x <= (GRAPH_WIDTH + 2 * MARGIN) * s {
		return
	}

	y := hud.height - size.y - MARGIN * s
	card(hud, x, y, size.x, size.y)
	part_x := x + PAD * s
	for part in parts {
		draw_text(hud.fonts, part.role, part_x, y + PAD * s, part.text, part.color)
		part_x += text_size(hud.fonts, part.role, part.text).x
	}
}

// The help is laid out in rows of this height, headings included.
@(private = "file")
HELP_ROW :: 21

// Widths of the keys and of a whole column. Body text is 8.5 wide a letter.
@(private = "file")
HELP_KEYS :: 11 * 8.5

@(private = "file")
HELP_COLUMN :: HELP_KEYS + 24 * 8.5

@(private = "file")
HELP_GAP :: 28

@(private = "file")
HELP_MOST_COLUMNS :: 4

@(private = "file")
Help_Layout :: struct {
	columns: int,
	first:   [HELP_MOST_COLUMNS + 1]int, // section of each column
	size:    [2]f32, // at a scale of 1
}

// The sections in up to `columns` columns, in order, as short as that goes.
@(private = "file")
help_layout :: proc(columns: int) -> (layout: Help_Layout) {
	// A heading, the rows and a row of space, but for the last in a column.
	longest := 0
	for section in HELP {
		longest = max(longest, len(section.rows) + 2)
	}
	for limit := longest;; limit += 1 {
		column, used := 0, 0
		layout.first = {}
		for section, i in HELP {
			rows := len(section.rows) + 2
			if used + rows > limit {
				column, used = column + 1, 0
				if column >= columns {
					break
				}
				layout.first[column] = i
			}
			used += rows
		}
		if column < columns {
			layout.columns = column + 1
			layout.first[column + 1] = len(HELP)
			layout.size = {
				f32(column + 1) * (HELP_COLUMN + HELP_GAP) - HELP_GAP + 4 * PAD,
				f32(limit - 1) * HELP_ROW + 4 * PAD,
			}
			return layout
		}
	}
}

// The layout that can be drawn the largest in the window, up to `scale`.
@(private = "file")
fit_help :: proc(width, height, scale: f32) -> (best: Help_Layout, fitted: f32) {
	for columns in 1 ..= HELP_MOST_COLUMNS {
		layout := help_layout(columns)
		fit := min(scale, width / layout.size.x, height / layout.size.y)
		if fit > fitted {
			best, fitted = layout, fit
		}
	}
	return best, fitted
}

@(private = "file")
draw_help :: proc(hud: ^Hud, layout: Help_Layout) {
	s := hud.scale
	size := layout.size * s
	x, y := (hud.width - size.x) / 2, (hud.height - size.y) / 2
	fill(hud.renderer, 0, 0, hud.width, hud.height, {0, 0, 0, 140})
	rounded_rect(hud.renderer, x, y, size.x, size.y, RADIUS * s, {18, 21, 29, 244})
	for column in 0 ..< layout.columns {
		left := x + (2 * PAD + f32(column) * (HELP_COLUMN + HELP_GAP)) * s
		line := y + 2 * PAD * s
		for section in HELP[layout.first[column]:layout.first[column + 1]] {
			draw_text(hud.fonts, .Body, left, line, section.name, ACCENT)
			line += HELP_ROW * s
			for row in section.rows {
				draw_text(hud.fonts, .Body, left, line, row[0], TEXT)
				draw_text(hud.fonts, .Body, left + HELP_KEYS * s, line, row[1], DIM)
				line += HELP_ROW * s
			}
			line += HELP_ROW * s
		}
	}
}

// The display's scale, held down where the window is too small for it.
@(private = "file")
overlay_scale :: proc(window: ^sdl3.Window, width, height: f32) -> f32 {
	scale := sdl3.GetWindowDisplayScale(window)
	if scale <= 0 {
		scale = 1
	}
	return clamp(scale, 0.75, max(0.75, min(width / 640, height / 440)))
}

@(private)
draw_overlay :: proc(d: ^State) {
	window_w, window_h: c.int
	if !sdl3.GetRenderOutputSize(d.renderer, &window_w, &window_h) {
		return
	}

	hud := Hud {
		renderer = d.renderer,
		fonts    = &d.fonts,
		width    = f32(window_w),
		height   = f32(window_h),
	}

	hud.scale = overlay_scale(d.window, hud.width, hud.height)
	help: Help_Layout
	if d.settings.help {
		help, hud.scale = fit_help(hud.width, hud.height, hud.scale)
	}

	fonts_scale(&d.fonts, hud.scale)
	sdl3.SetRenderDrawBlendMode(d.renderer, sdl3.BLENDMODE_BLEND)
	// A new model fades in from the background.
	age := sdl3.GetTicksNS() - d.loaded_ns
	if d.loaded_ns != 0 && age < FADE_NS {
		alpha := u8(255 * (1 - f64(age) / FADE_NS))
		fill(d.renderer, 0, 0, hud.width, hud.height, {14, 16, 20, alpha})
	}
	if d.settings.overlay && d.model.draws > 0 && !d.settings.help {
		draw_model_card(&hud, d)
		draw_render_card(&hud, d)
		draw_graph(&hud, d)
		draw_hint(&hud, d.flying)
	}

	message := string(d.toast[:d.toast_length]) if d.now_ns < d.toast_until else ""
	// A load says so for as long as it takes.
	if message == "" && d.loader.thread != nil {
		dots := "..."
		message = fmt.tprintf(
			"loading %s %s",
			model_name(d.loader.request.path),
			dots[:1 + d.now_ns / 300_000_000 % 3],
		)
	}
	if message != "" {
		toast := [1]Line{{message, .Body, TEXT}}
		size := lines_size(&hud, toast[:])
		x := max(0, (hud.width - size.x) / 2)
		panel(&hud, x, hud.height - TOAST_BOTTOM * hud.scale - size.y, toast[:])
	}
	if d.settings.help {
		draw_help(&hud, help)
	}
}
