package window

// The overlay drawn over the rendered frame, in window pixels: the model, what is
// switched on, how fast it goes, and the keys. Metrics are for a display scale of 1.

import "core:c"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "src:backdrop"
import "src:catalogue"
import "src:logs"
import "src:tiled"
import "vendor:sdl3"

@(private)
MARGIN :: 14

@(private)
PAD :: 14

@(private)
RADIUS :: 8

@(private)
LINE_GAP :: 4

// Between groups of lines in a panel.
@(private)
GROUP_GAP :: 10

// The overlay is drawn anew this often, or when something it shows is changed by hand:
// numbers that change with every frame cannot be read.
@(private = "file")
REDRAW_NS :: 100_000_000

// Of the frame rate panel.
@(private = "file")
PACE_WIDTH :: 372

@(private = "file")
TOAST_BOTTOM :: 84

@(private = "file")
FADE_NS :: 450_000_000

// Longer names are cut, so that the panels at the top cannot meet.
@(private = "file")
NAME_RUNES :: 28

// The least window, at a scale of 1, for the panels in full. A smaller one shows what
// matters most in each.
@(private = "file")
ROOMY :: [2]f32{960, 600}

@(private)
TEXT :: Color{236, 238, 244, 255}

@(private)
DIM :: Color{160, 168, 186, 255}

@(private)
ACCENT :: Color{110, 231, 210, 255}

@(private = "file")
WARN :: Color{255, 205, 110, 255}

@(private = "file")
ALARM :: Color{255, 122, 122, 255}

@(private = "file")
PANEL :: Color{13, 15, 21, 226}

@(private)
KEYCAP :: Color{52, 58, 72, 255}

@(private)
RULE :: Color{255, 255, 255, 28}

@(private, rodata)
STAGE_NAMES := [Stage]string {
	.Backdrop = "backdrop",
	.Shadows  = "shadows",
	.Surfaces = "surfaces",
	.Glass    = "glass",
	.Finish   = "finish",
	.Upload   = "upload",
}

@(private = "file", rodata)
STAGE_COLORS := [Stage]Color {
	.Backdrop = {118, 146, 214, 255},
	.Shadows  = {168, 134, 214, 255},
	.Surfaces = {110, 231, 210, 255},
	.Glass    = {132, 200, 240, 255},
	.Finish   = {240, 190, 110, 255},
	.Upload   = {214, 124, 140, 255},
}

@(private = "file")
Line :: struct {
	text:  string,
	role:  Role,
	color: Color,
}

@(private)
Hud :: struct {
	renderer:      ^sdl3.Renderer,
	fonts:         ^Fonts,
	scale:         f32,
	width, height: f32,
	roomy:         bool,
}

// The overlay as last drawn, in premultiplied colours.
@(private)
Hud_Cache :: struct {
	texture:  ^sdl3.Texture,
	size:     [2]c.int,
	drawn_ns: u64,
	shown:    Hud_Inputs,
}

// What changes the overlay at once.
@(private)
Hud_Inputs :: struct {
	settings:                   Settings,
	quality, index, anim_index: int,
	toast_until, loaded_ns:     u64,
	flying, moving, loading:    bool,
	log_count:                  int, // messages, while they are shown
	picker:                     int, // counts its changes
	anim_time:                  f32, // while it stands still
	anim_rate:                  int,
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
			{"double-click", "turn around a point"},
			{"wheel, ↑ ↓", "zoom"},
			{"R", "reset the view"},
			{"T", "turntable on / off"},
			{"C", "free camera on / off"},
			{"  mouse", "look around"},
			{"  W A S D", "fly"},
			{"  Q  E", "fly down / up"},
			{"  shift", "fly faster"},
			{"  wheel", "flying speed"},
		},
	},
	{
		"Model",
		{
			{"enter", "choose from a list"},
			{"← →", "previous / next model"},
			{"drop .glb", "open a model, .gltf too"},
			{"space", "pause the animation"},
			{"tab", "next animation"},
			{"shift ← →", "step through it"},
			{"page ↑ ↓", "faster / slower"},
			{"V", "next material variant"},
			{"Y", "try a bundled material"},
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
			{"backspace", "back to the original"},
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
			{"M", "30, 60 or 120 fps, or size"},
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
			{"U", "overlay full, small, off"},
			{"H, F1", "this help"},
			{"J", "log of this run"},
			{"esc", "back, then quit"},
		},
	},
}

@(private)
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

@(private)
draw_right :: proc(hud: ^Hud, role: Role, right, y: f32, text: string, color: Color) {
	draw_text(hud.fonts, role, right - text_size(hud.fonts, role, text).x, y, text, color)
}

// 15452 as "15,452".
@(private = "file")
grouped :: proc(value: int) -> string {
	if value < 1000 {
		return fmt.tprintf("%d", value)
	}
	return fmt.tprintf("%s,%03d", grouped(value / 1000), value % 1000)
}

@(private)
shortened :: proc(name: string, runes := NAME_RUNES) -> string {
	if utf8.rune_count_in_string(name) <= runes {
		return name
	}
	return fmt.tprintf("%s…", name[:utf8.rune_offset(name, runes - 1)])
}

@(private = "file")
draw_model_panel :: proc(hud: ^Hud, d: ^State) {
	lines := make([dynamic]Line, context.temp_allocator)
	name := model_name(d.models[d.index])
	append(&lines, Line{shortened(name), .Title, TEXT})
	entry, listed := catalogue.find(&d.catalogue, name)
	if listed && hud.roomy {
		note, _ := strings.remove_all(entry.note, "`", context.temp_allocator)
		append(&lines, Line{shortened(note, 64), .Body, TEXT})
	}

	size := fmt.tprintf(
		"%s %s in %d %s",
		grouped(d.model.triangles),
		"triangle" if d.model.triangles == 1 else "triangles",
		d.model.draws,
		"mesh" if d.model.draws == 1 else "meshes",
	)

	append(&lines, Line{size, .Small, DIM})
	if d.anim_count > 0 {
		state := "paused" if d.settings.paused else "playing"
		text := fmt.tprintf("animation %d of %d, %s", d.anim_index + 1, d.anim_count, state)
		append(&lines, Line{text, .Small, DIM})
	}

	place := fmt.tprintf("%d of %d", d.index + 1, len(d.models))
	if listed {
		place = fmt.tprintf("%s, %s", place, d.catalogue.sections[entry.section].title)
	}

	append(&lines, Line{place, .Small, DIM})
	panel(hud, MARGIN * hud.scale, MARGIN * hud.scale, lines[:])
}

// What the picture is made with, a name and its value on each row.
@(private = "file")
draw_state_panel :: proc(hud: ^Hud, d: ^State) {
	s := &d.settings
	refined := d.refined_ns != 0 && d.leaving_ns == 0
	shown := d.refined_size if refined else d.texture_size
	size := fmt.tprintf("%d×%d", shown.x, shown.y)
	if d.fb.height > 0 && shown.y < d.fb.height {
		size = fmt.tprintf("%s, %d%%", size, (shown.y * 100 + d.fb.height / 2) / d.fb.height)
	}

	rows := make([dynamic][2]string, context.temp_allocator)
	append(&rows, [2]string{"view", VIEW_NAMES[s.view]}, [2]string{"size", size})
	quality := QUALITIES[d.quality].name
	// A display that cannot show that rate evenly gets the next lower one that it can.
	if held := shown_fps(d); held > 0 && held < QUALITIES[d.quality].fps {
		quality = fmt.tprintf("%s, shown at %d", quality, held)
	}

	append(&rows, [2]string{"quality", quality})
	if hud.roomy {
		switch {
		case refined && s.supersample:
			samples := fmt.tprintf("%d of %d a pixel", d.refine.count, REFINE_SAMPLES)
			append(&rows, [2]string{"samples", samples})
		case d.supersampled:
			append(&rows, [2]string{"samples", "4 a pixel"})
		case:
			append(&rows, [2]string{"samples", "1, smooth edges" if s.antialias else "1 a pixel"})
		}

		light := "studio"
		switch {
		case !s.environment:
			light = "sun only"
		case d.has_sky:
			light = shortened(model_name(d.sky_path), 22)
		case s.backdrop == .Sky:
			light = "open sky"
		}

		append(&rows, [2]string{"light", light})
		if d.has_sky && d.exposure != 1 {
			append(&rows, [2]string{"exposure", fmt.tprintf("%.2f", d.exposure)})
		}
		if light, found := tiled.authored_sun(d.model.lights[:]);
		   !found || light.color * light.intensity != {} {
			height := math.to_degrees(math.asin(clamp(sun(d.model).y, -1, 1)))
			append(&rows, [2]string{"sun", fmt.tprintf("%.0f° high", height)})
		}
		if !d.has_sky {
			names := [backdrop.Style]string {
				.Studio = "studio",
				.Sky    = "sky",
				.Night  = "night",
			}
			append(&rows, [2]string{"backdrop", names[s.backdrop]})
		}

		append(&rows, [2]string{"shadows", "soft" if s.soft_shadows else "hard"})
		material := "the model's own"
		if d.surface != nil {
			material = model_name(d.surface_path)
		} else if d.model.assets.variant_index >= 0 {
			material = d.model.assets.variant_names[d.model.assets.variant_index]
		}

		append(&rows, [2]string{"material", shortened(material, 22)})
		if s.occlusion || s.bloom {
			extra := "occlusion, bloom"
			if !s.bloom {
				extra = "occlusion"
			} else if !s.occlusion {
				extra = "bloom"
			}
			append(&rows, [2]string{"effects", extra})
		}

		threads := tiled.worker_count(d.tiles)
		append(&rows, [2]string{"runs on", fmt.tprintf("CPU, %d threads", threads)})
	}

	names, values: f32
	height := text_size(hud.fonts, .Small, "x").y
	for row in rows {
		names = max(names, text_size(hud.fonts, .Small, row[0]).x)
		values = max(values, text_size(hud.fonts, .Small, row[1]).x)
	}

	line := height + LINE_GAP * hud.scale
	pad := PAD * hud.scale
	w := names + GROUP_GAP * 2 * hud.scale + values + 2 * pad
	h := f32(len(rows)) * line - LINE_GAP * hud.scale + 2 * pad
	x, y := hud.width - w - MARGIN * hud.scale, MARGIN * hud.scale
	card(hud, x, y, w, h)
	for row, i in rows {
		at := y + pad + f32(i) * line
		draw_text(hud.fonts, .Small, x + pad, at, row[0], DIM)
		draw_right(hud, .Small, x + w - pad, at, row[1], ACCENT if i == 0 else TEXT)
	}
}

// Frame rates of the last moving frames.
@(private = "file")
Pace :: struct {
	average, slowest: f32, // slowest: of the worst hundredth, at least one frame
	fastest:          f32, // of the best twentieth
	latest_ms:        f32, // the mean of a quarter of a second or so
}

@(private = "file")
pace :: proc(d: ^State) -> (result: Pace, found: bool) {
	kept: [HISTORY_FRAMES]f32
	count := 0
	sum: f32
	for ms in d.history {
		if ms > 0 {
			kept[count] = ms
			count += 1
			sum += ms
		}
	}
	if count == 0 {
		return {}, false
	}

	slice.sort(kept[:count])
	result.average = 1000 * f32(count) / sum
	result.slowest = 1000 / kept[count - 1 - count / 100]
	result.fastest = 1000 / max(kept[count / 20], 0.1)
	recent, frames: f32
	for back in 1 ..= HISTORY_FRAMES {
		ms := d.history[(d.history_next + HISTORY_FRAMES - back) % HISTORY_FRAMES]
		if ms <= 0 || recent > 250 {
			break
		}
		recent += ms
		frames += 1
	}

	result.latest_ms = recent / max(frames, 1)
	return result, true
}

@(private = "file")
draw_pace_panel :: proc(hud: ^Hud, d: ^State) {
	PLOT :: 64
	AXIS :: 30 // room for the marks

	s := hud.scale
	pad := PAD * s
	small := text_size(hud.fonts, .Small, "x").y
	big := text_size(hud.fonts, .Title, "x").y
	row := small + LINE_GAP * s
	h := 2 * pad + big + GROUP_GAP * s + PLOT * s
	if hud.roomy {
		h += 2 * GROUP_GAP * s + 8 * s + 2 * row - LINE_GAP * s
	}

	w := f32(PACE_WIDTH) * s
	x, y := MARGIN * s, hud.height - h - MARGIN * s
	card(hud, x, y, w, h)
	speed, found := pace(d)
	left, right := x + pad, x + w - pad

	// A view that has stopped has no frame rate, only what its last frame cost.
	target := shown_fps(d)
	color := TEXT
	if !d.moving || !found {
		draw_text(hud.fonts, .Title, left, y + pad, "at rest", TEXT)
	} else {
		if target > 0 && 1000 / speed.latest_ms < 0.85 * f32(target) {
			color = WARN
		}

		rate := fmt.tprintf("%.0f fps", 1000 / speed.latest_ms)
		draw_text(hud.fonts, .Title, left, y + pad, rate, color)
	}

	cost := fmt.tprintf("%.1f ms a frame", speed.latest_ms if d.moving && found else d.frame_ms)
	detail := cost
	if found {
		detail = fmt.tprintf(
			"avg %.0f  low %.0f  %.1f ms",
			speed.average,
			speed.slowest,
			speed.latest_ms,
		)
	}

	draw_right(hud, .Small, right, y + pad + big - small, detail, DIM)
	// The scale fits the fastest frames, so that every rate has room to show.
	top := y + pad + big + GROUP_GAP * s
	bottom := top + PLOT * s
	plot := w - 2 * pad - AXIS * s
	highest: f32 = 60
	for highest < max(speed.fastest * 0.95, f32(target)) && highest < 480 {
		highest *= 2
	}
	for quarter in 1 ..= 4 {
		value := highest * f32(quarter) / 4
		line := bottom - PLOT * s * f32(quarter) / 4
		fill(hud.renderer, left, line, plot, max(1, math.floor(s)), RULE)
		if hud.roomy || quarter % 2 == 0 {
			label := fmt.tprintf("%.0f", value)
			marked := f32(target) == value
			draw_right(hud, .Small, right, line - small / 2, label, TEXT if marked else DIM)
		}
	}

	draw_curve(hud, d, left, bottom, plot, PLOT * s, highest)
	if target > 0 {
		// The rate aimed for, dashed.
		line := bottom - PLOT * s * f32(target) / highest
		for dash := left; dash < left + plot; dash += 8 * s {
			fill(
				hud.renderer,
				dash,
				line,
				min(4 * s, left + plot - dash),
				max(1, math.round(s)),
				WARN,
			)
		}
	}
	if !hud.roomy {
		return
	}

	// Where the time goes: one bar, then what its colours are.
	total: f32
	for ms in d.stages {
		total += ms
	}

	bar := bottom + GROUP_GAP * s
	at := left
	for ms, stage in d.stages {
		part := (right - left) * ms / max(total, 0.01)
		fill(hud.renderer, at, bar, part, 8 * s, STAGE_COLORS[stage])
		at += part
	}

	legend := bar + 8 * s + GROUP_GAP * s
	column := (right - left) / 3
	for ms, stage in d.stages {
		k := int(stage)
		cell_x, cell_y := left + f32(k % 3) * column, legend + f32(k / 3) * row
		dot := math.round(small * 0.5)
		fill(hud.renderer, cell_x, cell_y + (small - dot) / 2, dot, dot, STAGE_COLORS[stage])
		label := fmt.tprintf("%s %.0f" if ms >= 9.95 else "%s %.1f", STAGE_NAMES[stage], ms)
		draw_text(hud.fonts, .Small, cell_x + dot + 5 * s, cell_y, label, DIM)
	}
}

// The rate of each frame in the history as a filled curve, in one call.
@(private = "file")
draw_curve :: proc(hud: ^Hud, d: ^State, left, bottom, width, height, highest: f32) {
	paint :: proc(color: Color, alpha: f32) -> sdl3.FColor {
		return {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, alpha}
	}

	// For each frame the ground under it, then the four corners of the line to it, which
	// is as thick on a steep piece as on a level one.
	vertices: [HISTORY_FRAMES * 6]sdl3.Vertex
	indices: [(HISTORY_FRAMES - 1) * 12]c.int
	half := max(0.75 * hud.scale, 0.6)
	count, drawn := 0, 0
	before: [2]f32
	for i in 0 ..< HISTORY_FRAMES {
		ms := d.history[(d.history_next + i) % HISTORY_FRAMES]
		if ms <= 0 {
			continue
		}

		here := [2]f32 {
			left + width * f32(i) / (HISTORY_FRAMES - 1),
			bottom - height * min(1000 / ms / highest, 1),
		}

		v := count * 6
		vertices[v] = {
			position = {here.x, here.y},
			color    = paint(ACCENT, 0.30),
		}
		vertices[v + 1] = {
			position = {here.x, bottom},
			color    = paint(ACCENT, 0.06),
		}
		if count > 0 {
			step := here - before
			side := [2]f32{-step.y, step.x} * (half / max(math.hypot(step.x, step.y), 0.001))
			corners := [4][2]f32{before - side, before + side, here - side, here + side}
			for corner, k in corners {
				vertices[v + 2 + k] = {
					position = {corner.x, corner.y},
					color    = paint(ACCENT, 1),
				}
			}

			a, b, l := c.int(v - 6), c.int(v), c.int(v + 2)
			quads := [12]c.int{a, b, a + 1, b, b + 1, a + 1, l, l + 1, l + 2, l + 1, l + 3, l + 2}
			copy(indices[drawn:], quads[:])
			drawn += 12
		}

		before = here
		count += 1
	}
	if drawn > 0 {
		sdl3.RenderGeometry(
			hud.renderer,
			nil,
			raw_data(vertices[:]),
			c.int(count * 6),
			raw_data(indices[:]),
			c.int(drawn),
		)
	}
}

@(private = "file")
hints_height :: proc(hud: ^Hud) -> f32 {
	return text_size(hud.fonts, .Small, "x").y + (4 + 2 * 9) * hud.scale
}

// The keys worth knowing, each on a cap.
@(private = "file")
draw_hints :: proc(hud: ^Hud, flying: bool) {
	orbiting := [][2]string {
		{"enter", "list"},
		{"← →", "model"},
		{"N", "panorama"},
		{"Y", "material"},
		{"M", "quality"},
		{"C", "fly"},
		{"H", "all keys"},
	}
	aloft := [][2]string {
		{"W A S D", "move"},
		{"Q E", "down, up"},
		{"shift", "faster"},
		{"M", "quality"},
		{"C", "back to orbit"},
		{"H", "all keys"},
	}

	hints := aloft if flying else orbiting
	s := hud.scale
	cap, gap, apart := 6 * s, 6 * s, 14 * s

	extent :: proc(hud: ^Hud, hint: [2]string, cap, gap: f32) -> f32 {
		key := text_size(hud.fonts, .Small, hint[0]).x
		return key + 2 * cap + gap + text_size(hud.fonts, .Small, hint[1]).x
	}

	// As many as fit beside the panel on the left, the last ones first.
	room := hud.width - (PACE_WIDTH + 3 * MARGIN) * s - 2 * PAD * s
	used: f32
	first := len(hints)
	for first > 0 {
		next := extent(hud, hints[first - 1], cap, gap) + (apart if first < len(hints) else 0)
		if used + next > room {
			break
		}
		used += next
		first -= 1
	}
	if first == len(hints) {
		return
	}

	small := text_size(hud.fonts, .Small, "x").y
	h := hints_height(hud)
	w := used + 2 * PAD * s
	x, y := hud.width - w - MARGIN * s, hud.height - h - MARGIN * s
	card(hud, x, y, w, h)
	at, line := x + PAD * s, y + (h - small) / 2
	for hint in hints[first:] {
		key := text_size(hud.fonts, .Small, hint[0]).x
		rounded_rect(hud.renderer, at, line - 3 * s, key + 2 * cap, small + 6 * s, 4 * s, KEYCAP)
		draw_text(hud.fonts, .Small, at + cap, line, hint[0], TEXT)
		at += key + 2 * cap + gap
		draw_text(hud.fonts, .Small, at, line, hint[1], DIM)
		at += text_size(hud.fonts, .Small, hint[1]).x + apart
	}
}

// The frame rate alone.
@(private = "file")
draw_compact :: proc(hud: ^Hud, d: ^State) {
	speed, found := pace(d)
	text := fmt.tprintf("at rest, %.0f ms", d.frame_ms)
	if d.moving && found {
		text = fmt.tprintf("%.0f fps, %.1f ms", 1000 / speed.latest_ms, speed.latest_ms)
	}
	panel(hud, MARGIN * hud.scale, MARGIN * hud.scale, {{text, .Body, TEXT}})
}

// Messages shown at most, in a window with room and in a small one.
@(private = "file")
LOG_ROWS :: 14

@(private = "file")
LOG_ROWS_SMALL :: 8

// The log needs this much height, at a scale of 1, to show all its rows below the
// panels at the top.
@(private = "file")
LOG_HEIGHT :: 720

// The latest messages along the bottom of the window. Returns the card's height.
@(private = "file")
draw_log :: proc(hud: ^Hud) -> f32 {
	// In letters, which are all as wide.
	SECONDS :: 9
	LEVEL :: 9
	AREA :: 13

	s := hud.scale
	pad := PAD * s
	letter := text_size(hud.fonts, .Small, "x")
	title := text_size(hud.fonts, .Title, "x").y
	row := letter.y + LINE_GAP * s
	limit := LOG_ROWS if hud.roomy && hud.height >= LOG_HEIGHT * s else LOG_ROWS_SMALL
	x, w := MARGIN * s, hud.width - 2 * MARGIN * s
	h := 2 * pad + title + GROUP_GAP * s + f32(limit) * row - LINE_GAP * s
	y := hud.height - h - MARGIN * s
	card(hud, x, y, w, h)

	left, right := x + pad, x + w - pad
	letters := int((right - left) / max(letter.x, 1))
	draw_text(hud.fonts, .Title, left, y + pad, "log", TEXT)
	path := logs.path()
	room := letters - 8
	if runes := utf8.rune_count_in_string(path); runes > room {
		path = fmt.tprintf("…%s", path[utf8.rune_offset(path, runes - room + 1):])
	}

	draw_right(hud, .Small, right, y + pad + title - letter.y, path, DIM)
	at := y + pad + title + GROUP_GAP * s
	records: [LOG_ROWS]logs.Record
	count := logs.recent(records[:limit])
	if count == 0 {
		draw_text(hud.fonts, .Small, left, at, "nothing yet", DIM)
	}
	for &record in records[:count] {
		color := DIM
		#partial switch record.level {
		case .Warning:
			color = WARN
		case .Error, .Fatal:
			color = ALARM
		}

		text := string(record.text[:record.length])
		column := left
		draw_text(hud.fonts, .Small, column, at, fmt.tprintf("%7.1f", record.seconds), DIM)
		column += SECONDS * letter.x
		draw_text(hud.fonts, .Small, column, at, logs.level_name(record.level), color)
		column += LEVEL * letter.x
		draw_text(hud.fonts, .Small, column, at, logs.area_name(record.area), DIM)
		column += AREA * letter.x
		cut := shortened(text, max(letters - SECONDS - LEVEL - AREA, 8))
		draw_text(hud.fonts, .Small, column, at, cut, TEXT)
		at += row
	}
	return h
}

// The help is laid out in rows of this height, headings included.
@(private = "file")
HELP_ROW :: 21

// Widths of the keys and of a whole column. Body text is 8.5 wide a letter.
@(private = "file")
HELP_KEYS :: 13 * 8.5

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
	return clamp(scale, 0.75, max(0.75, min(width / 720, height / 480)))
}

// Puts the overlay over the frame, drawing it anew only when it is due.
@(private)
draw_overlay :: proc(d: ^State) {
	cache := &d.hud
	size: [2]c.int
	if !sdl3.GetRenderOutputSize(d.renderer, &size.x, &size.y) {
		return
	}

	sdl3.SetRenderDrawBlendMode(d.renderer, sdl3.BLENDMODE_BLEND)
	now := sdl3.GetTicksNS()
	// A new model fades in from the background.
	age := now - d.loaded_ns
	if d.loaded_ns != 0 && age < FADE_NS {
		alpha := u8(255 * (1 - f64(age) / FADE_NS))
		fill(d.renderer, 0, 0, f32(size.x), f32(size.y), {14, 16, 20, alpha})
	}
	if cache.texture == nil || cache.size != size {
		sdl3.DestroyTexture(cache.texture)
		cache.texture = sdl3.CreateTexture(d.renderer, .ARGB8888, .TARGET, size.x, size.y)
		if cache.texture == nil {
			return
		}
		sdl3.SetTextureBlendMode(cache.texture, sdl3.BLENDMODE_BLEND_PREMULTIPLIED)
		cache.size, cache.drawn_ns = size, 0
	}

	inputs := Hud_Inputs {
		settings    = d.settings,
		quality     = d.quality,
		index       = d.index,
		anim_index  = d.anim_index,
		toast_until = d.toast_until if d.now_ns < d.toast_until else 0,
		loaded_ns   = d.loaded_ns,
		flying      = d.flying,
		moving      = d.moving,
		loading     = d.loader.thread != nil,
		log_count   = logs.count() if d.settings.log else 0,
		picker      = d.picker.changes,
		anim_time   = d.anim_time if d.settings.paused || d.timeline.scrubbing else 0,
		anim_rate   = d.timeline.rate,
	}
	if cache.drawn_ns == 0 || now - cache.drawn_ns >= REDRAW_NS || inputs != cache.shown {
		cache.drawn_ns, cache.shown = now, inputs
		sdl3.SetRenderTarget(d.renderer, cache.texture)
		sdl3.SetRenderDrawColor(d.renderer, 0, 0, 0, 0)
		sdl3.RenderClear(d.renderer)
		draw_panels(d, f32(size.x), f32(size.y))
		sdl3.SetRenderTarget(d.renderer, nil)
	}
	sdl3.RenderTexture(d.renderer, cache.texture, nil, nil)
}

@(private = "file")
draw_panels :: proc(d: ^State, width, height: f32) {
	hud := Hud {
		renderer = d.renderer,
		fonts    = &d.fonts,
		width    = width,
		height   = height,
	}

	hud.scale = overlay_scale(d.window, width, height)
	hud.roomy = width >= ROOMY.x * hud.scale && height >= ROOMY.y * hud.scale
	help: Help_Layout
	if d.settings.help {
		help, hud.scale = fit_help(width, height, hud.scale)
	}

	fonts_scale(&d.fonts, hud.scale)
	toast_bottom := TOAST_BOTTOM * hud.scale
	d.timeline.area, d.timeline.bar = {}, {}
	if d.model.draws > 0 && !d.settings.help {
		switch d.settings.overlay {
		case .Full:
			draw_state_panel(&hud, d)
			if !d.picker.open {
				draw_model_panel(&hud, d)
			}
			if !d.picker.open && !d.settings.log {
				draw_pace_panel(&hud, d)
				draw_hints(&hud, d.flying)
				if d.anim_count > 0 {
					below := hints_height(&hud) + MARGIN * hud.scale
					beside := (PACE_WIDTH + 2 * MARGIN) * hud.scale
					reach := draw_timeline(&hud, d, below, beside)
					toast_bottom = max(toast_bottom, reach + MARGIN * hud.scale)
				}
			}
		case .Compact:
			if !d.picker.open {
				draw_compact(&hud, d)
			}
		case .Off:
		}
	}
	if d.picker.open {
		draw_picker(&hud, d)
	} else if d.settings.log && !d.settings.help {
		toast_bottom = draw_log(&hud) + 2 * MARGIN * hud.scale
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
		line := [1]Line{{message, .Body, TEXT}}
		size := lines_size(&hud, line[:])
		x := max(0, (width - size.x) / 2)
		panel(&hud, x, height - toast_bottom - size.y, line[:])
	}
	if d.settings.help {
		draw_help(&hud, help)
	}
}
