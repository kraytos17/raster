package window

// The overlay drawn over the rendered frame, in window pixels: the model, what is
// switched on, how fast it goes, and the keys. Metrics are for a display scale of 1.

import "core:c"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "src:app/window/content"
import "src:app/window/pacing"
import "src:app/window/prefs"
import "src:app/window/ui"
import "src:backdrop"
import "src:catalogue"
import "src:logs"
import "src:tiled"
import "vendor:sdl3"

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

// The least window, at a scale of 1, for the panels in full. A smaller one shows what
// matters most in each.
@(private = "file")
ROOMY :: [2]f32{960, 600}

@(private = "file", rodata)
STAGE_COLORS := [pacing.Stage]ui.Color {
	.Backdrop = {118, 146, 214, 255},
	.Shadows  = {168, 134, 214, 255},
	.Surfaces = {110, 231, 210, 255},
	.Glass    = {132, 200, 240, 255},
	.Finish   = {240, 190, 110, 255},
	.Upload   = {214, 124, 140, 255},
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
	settings:                Settings,
	quality:                 prefs.Quality,
	index, anim_index:       int,
	toast_until, loaded_ns:  u64,
	flying, moving, loading: bool,
	log_count:               int, // messages, while they are shown
	picker:                  int, // counts its changes
	anim_time:               f32, // while it stands still
	anim_rate:               int,
	paused:                  bool,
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
draw_model_panel :: proc(hud: ^ui.Canvas, d: ^State) {
	lines: [dynamic; 8]ui.Line
	name := content.model_name(d.content.paths[d.content.index])
	append(&lines, ui.Line{ui.shortened(name), .Title, ui.TEXT})
	entry, listed := catalogue.find(&d.content.listing, name)
	if listed && hud.roomy {
		note, _ := strings.remove_all(entry.note, "`", context.temp_allocator)
		append(&lines, ui.Line{ui.shortened(note, 64), .Body, ui.TEXT})
	}

	size := fmt.tprintf(
		"%s %s in %d %s",
		grouped(d.content.model.triangles),
		"triangle" if d.content.model.triangles == 1 else "triangles",
		d.content.model.draws,
		"mesh" if d.content.model.draws == 1 else "meshes",
	)

	append(&lines, ui.Line{size, .Small, ui.DIM})
	if d.playback.clips > 0 {
		state := "paused" if d.playback.paused else "playing"
		text := fmt.tprintf("animation %d of %d, %s", d.playback.clip + 1, d.playback.clips, state)
		append(&lines, ui.Line{text, .Small, ui.DIM})
	}

	place := fmt.tprintf("%d of %d", d.content.index + 1, len(d.content.paths))
	if listed {
		place = fmt.tprintf("%s, %s", place, d.content.listing.sections[entry.section].title)
	}

	append(&lines, ui.Line{place, .Small, ui.DIM})
	ui.panel(hud, ui.MARGIN * hud.scale, ui.MARGIN * hud.scale, lines[:])
}

@(private = "file", rodata)
BACKDROP_NAMES := [backdrop.Style]string {
	.Studio = "studio",
	.Sky    = "sky",
	.Night  = "night",
}

// What the picture is made with, a name and its value on each row.
@(private = "file")
draw_state_panel :: proc(hud: ^ui.Canvas, d: ^State) {
	s := &d.settings
	_, refined := d.rest.phase.(Appearing)
	shown := d.rest.picture.size if refined else d.display.picture.size
	size := fmt.tprintf("%d×%d", shown.x, shown.y)
	if d.fb.height > 0 && shown.y < d.fb.height {
		size = fmt.tprintf("%s, %d%%", size, (shown.y * 100 + d.fb.height / 2) / d.fb.height)
	}

	rows: [dynamic; 16][2]string
	append(&rows, [2]string{"view", prefs.VIEW_NAMES[s.view]}, [2]string{"size", size})
	quality := prefs.QUALITIES[d.quality].name
	// A display that cannot show that rate evenly gets the next lower one that it can.
	if held := shown_fps(d); held > 0 && held < prefs.QUALITIES[d.quality].fps {
		quality = fmt.tprintf("%s, shown at %d", quality, held)
	}

	append(&rows, [2]string{"quality", quality})
	if hud.roomy {
		switch {
		case refined && .Supersample in s.toggles:
			samples := fmt.tprintf("%d of %d a pixel", d.rest.sum.count, REFINE_SAMPLES)
			append(&rows, [2]string{"samples", samples})
		case d.frame.supersampled:
			append(&rows, [2]string{"samples", "4 a pixel"})
		case:
			append(
				&rows,
				[2]string {
					"samples",
					"1, smooth edges" if .Antialias in s.toggles else "1 a pixel",
				},
			)
		}

		panorama, lit := d.content.panorama.?
		light := "studio"
		switch {
		case .Environment not_in s.toggles:
			light = "sun only"
		case lit:
			light = ui.shortened(content.model_name(panorama.path), 22)
		case s.backdrop == .Sky:
			light = "open sky"
		}

		append(&rows, [2]string{"light", light})
		if lit && panorama.exposure != 1 {
			append(&rows, [2]string{"exposure", fmt.tprintf("%.2f", panorama.exposure)})
		}
		if light, found := tiled.authored_sun(d.content.model.lights[:]);
		   !found || light.color * light.intensity != {} {
			height := math.to_degrees(math.asin(clamp(content.sun(d.content.model).y, -1, 1)))
			append(&rows, [2]string{"sun", fmt.tprintf("%.0f° high", height)})
		}
		if !lit {
			append(&rows, [2]string{"backdrop", BACKDROP_NAMES[s.backdrop]})
		}

		append(&rows, [2]string{"shadows", "soft" if .Soft_Shadows in s.toggles else "hard"})
		material := "the model's own"
		if d.content.surface.material != nil {
			material = content.model_name(d.content.surface.path)
		} else if d.content.model.assets.variant_index >= 0 {
			material = d.content.model.assets.variant_names[d.content.model.assets.variant_index]
		}

		append(&rows, [2]string{"material", ui.shortened(material, 22)})
		if effects := s.toggles & {.Occlusion, .Bloom}; effects != {} {
			extra := "occlusion, bloom"
			if .Bloom not_in effects {
				extra = "occlusion"
			} else if .Occlusion not_in effects {
				extra = "bloom"
			}
			append(&rows, [2]string{"effects", extra})
		}

		threads := tiled.worker_count(d.tiles)
		append(&rows, [2]string{"runs on", fmt.tprintf("CPU, %d threads", threads)})
	}

	names, values: f32
	height := ui.text_size(hud.fonts, .Small, "x").y
	for row in rows {
		names = max(names, ui.text_size(hud.fonts, .Small, row[0]).x)
		values = max(values, ui.text_size(hud.fonts, .Small, row[1]).x)
	}

	line := height + ui.LINE_GAP * hud.scale
	pad := ui.PAD * hud.scale
	w := names + ui.GROUP_GAP * 2 * hud.scale + values + 2 * pad
	h := f32(len(rows)) * line - ui.LINE_GAP * hud.scale + 2 * pad
	x, y := hud.width - w - ui.MARGIN * hud.scale, ui.MARGIN * hud.scale
	ui.card(hud, x, y, w, h)
	for row, i in rows {
		at := y + pad + f32(i) * line
		ui.draw_text(hud.fonts, .Small, x + pad, at, row[0], ui.DIM)
		ui.draw_right(hud, .Small, x + w - pad, at, row[1], ui.ACCENT if i == 0 else ui.TEXT)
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
	kept: [dynamic; pacing.HISTORY_FRAMES]f32
	sum: f32
	for ms in d.stats.history.ms {
		if ms > 0 {
			append(&kept, ms)
			sum += ms
		}
	}

	count := len(kept)
	if count == 0 {
		return {}, false
	}

	slice.sort(kept[:])
	result.average = 1000 * f32(count) / sum
	result.slowest = 1000 / kept[count - 1 - count / 100]
	result.fastest = 1000 / max(kept[count / 20], 0.1)
	recent, frames: f32
	for back in 1 ..= pacing.HISTORY_FRAMES {
		ms :=
			d.stats.history.ms[(d.stats.history.next + pacing.HISTORY_FRAMES - back) % pacing.HISTORY_FRAMES]
		if ms <= 0 || recent > 250 {
			break
		}
		recent += ms
		frames += 1
	}

	result.latest_ms = recent / max(frames, 1)
	return result, true
}

// Where the time of a frame goes: one bar, then what its colours are, in rows of `row`.
@(private = "file")
draw_stages :: proc(hud: ^ui.Canvas, stages: [pacing.Stage]f32, left, right, bar, row: f32) {
	s := hud.scale
	small := ui.text_size(hud.fonts, .Small, "x").y
	// Where the time goes: one bar, then what its colours are.
	total: f32
	for ms in stages {
		total += ms
	}

	at := left
	for ms, stage in stages {
		part := (right - left) * ms / max(total, 0.01)
		ui.fill(hud.renderer, at, bar, part, 8 * s, STAGE_COLORS[stage])
		at += part
	}

	legend := bar + 8 * s + ui.GROUP_GAP * s
	column := (right - left) / 3
	for ms, stage in stages {
		k := int(stage)
		cell_x, cell_y := left + f32(k % 3) * column, legend + f32(k / 3) * row
		dot := math.round(small * 0.5)
		ui.fill(hud.renderer, cell_x, cell_y + (small - dot) / 2, dot, dot, STAGE_COLORS[stage])
		label := fmt.tprintf("%s %.0f" if ms >= 9.95 else "%s %.1f", pacing.STAGE_NAMES[stage], ms)
		ui.draw_text(hud.fonts, .Small, cell_x + dot + 5 * s, cell_y, label, ui.DIM)
	}
}

@(private = "file")
draw_pace_panel :: proc(hud: ^ui.Canvas, d: ^State) {
	PLOT :: 64
	AXIS :: 30 // room for the marks

	s := hud.scale
	pad := ui.PAD * s
	small := ui.text_size(hud.fonts, .Small, "x").y
	big := ui.text_size(hud.fonts, .Title, "x").y
	row := small + ui.LINE_GAP * s
	h := 2 * pad + big + ui.GROUP_GAP * s + PLOT * s
	if hud.roomy {
		h += 2 * ui.GROUP_GAP * s + 8 * s + 2 * row - ui.LINE_GAP * s
	}

	w := f32(PACE_WIDTH) * s
	x, y := ui.MARGIN * s, hud.height - h - ui.MARGIN * s
	ui.card(hud, x, y, w, h)
	speed, found := pace(d)
	left, right := x + pad, x + w - pad

	// A view that has stopped has no frame rate, only what its last frame cost.
	target := shown_fps(d)
	color := ui.TEXT
	if !d.frame.moving || !found {
		ui.draw_text(hud.fonts, .Title, left, y + pad, "at rest", ui.TEXT)
	} else {
		if target > 0 && 1000 / speed.latest_ms < 0.85 * f32(target) {
			color = ui.WARN
		}

		rate := fmt.tprintf("%.0f fps", 1000 / speed.latest_ms)
		ui.draw_text(hud.fonts, .Title, left, y + pad, rate, color)
	}

	cost := fmt.tprintf(
		"%.1f ms a frame",
		speed.latest_ms if d.frame.moving && found else d.frame.cost_ms,
	)
	detail := cost
	if found {
		detail = fmt.tprintf(
			"avg %.0f  low %.0f  %.1f ms",
			speed.average,
			speed.slowest,
			speed.latest_ms,
		)
	}

	ui.draw_right(hud, .Small, right, y + pad + big - small, detail, ui.DIM)
	// The scale fits the fastest frames, so that every rate has room to show.
	top := y + pad + big + ui.GROUP_GAP * s
	bottom := top + PLOT * s
	plot := w - 2 * pad - AXIS * s
	highest: f32 = 60
	for highest < max(speed.fastest * 0.95, f32(target)) && highest < 480 {
		highest *= 2
	}
	for quarter in 1 ..= 4 {
		value := highest * f32(quarter) / 4
		line := bottom - PLOT * s * f32(quarter) / 4
		ui.fill(hud.renderer, left, line, plot, max(1, math.floor(s)), ui.RULE)
		if hud.roomy || quarter % 2 == 0 {
			label := fmt.tprintf("%.0f", value)
			marked := f32(target) == value
			ui.draw_right(
				hud,
				.Small,
				right,
				line - small / 2,
				label,
				ui.TEXT if marked else ui.DIM,
			)
		}
	}

	ui.draw_curve(
		hud,
		d.stats.history.ms[:],
		d.stats.history.next,
		left,
		bottom,
		plot,
		PLOT * s,
		highest,
	)
	if target > 0 {
		// The rate aimed for, dashed.
		line := bottom - PLOT * s * f32(target) / highest
		for dash := left; dash < left + plot; dash += 8 * s {
			ui.fill(
				hud.renderer,
				dash,
				line,
				min(4 * s, left + plot - dash),
				max(1, math.round(s)),
				ui.WARN,
			)
		}
	}
	if !hud.roomy {
		return
	}
	draw_stages(hud, d.stats.average, left, right, bottom + ui.GROUP_GAP * s, row)
}

@(private = "file")
hints_height :: proc(hud: ^ui.Canvas) -> f32 {
	return ui.text_size(hud.fonts, .Small, "x").y + (4 + 2 * 9) * hud.scale
}

@(private = "file", rodata)
ORBIT_HINTS := [?][2]string {
	{"enter", "list"},
	{"← →", "model"},
	{"N", "panorama"},
	{"Y", "material"},
	{"M", "quality"},
	{"C", "fly"},
	{"H", "all keys"},
}

@(private = "file", rodata)
ALOFT_HINTS := [?][2]string {
	{"W A S D", "move"},
	{"Q E", "down, up"},
	{"shift", "faster"},
	{"M", "quality"},
	{"C", "back to orbit"},
	{"H", "all keys"},
}

// The keys worth knowing, each on a cap.
@(private = "file")
draw_hints :: proc(hud: ^ui.Canvas, flying: bool) {
	hints := ALOFT_HINTS[:] if flying else ORBIT_HINTS[:]
	s := hud.scale
	cap, gap, apart := 6 * s, 6 * s, 14 * s

	extent :: proc(hud: ^ui.Canvas, hint: [2]string, cap, gap: f32) -> f32 {
		key := ui.text_size(hud.fonts, .Small, hint[0]).x
		return key + 2 * cap + gap + ui.text_size(hud.fonts, .Small, hint[1]).x
	}

	// As many as fit beside the panel on the left, the last ones first.
	room := hud.width - (PACE_WIDTH + 3 * ui.MARGIN) * s - 2 * ui.PAD * s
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

	small := ui.text_size(hud.fonts, .Small, "x").y
	h := hints_height(hud)
	w := used + 2 * ui.PAD * s
	x, y := hud.width - w - ui.MARGIN * s, hud.height - h - ui.MARGIN * s
	ui.card(hud, x, y, w, h)
	at, line := x + ui.PAD * s, y + (h - small) / 2
	for hint in hints[first:] {
		key := ui.text_size(hud.fonts, .Small, hint[0]).x
		ui.rounded_rect(
			hud.renderer,
			at,
			line - 3 * s,
			key + 2 * cap,
			small + 6 * s,
			4 * s,
			ui.KEYCAP,
		)

		ui.draw_text(hud.fonts, .Small, at + cap, line, hint[0], ui.TEXT)
		at += key + 2 * cap + gap
		ui.draw_text(hud.fonts, .Small, at, line, hint[1], ui.DIM)
		at += ui.text_size(hud.fonts, .Small, hint[1]).x + apart
	}
}

// The frame rate alone.
@(private = "file")
draw_compact :: proc(hud: ^ui.Canvas, d: ^State) {
	speed, found := pace(d)
	text := fmt.tprintf("at rest, %.0f ms", d.frame.cost_ms)
	if d.frame.moving && found {
		text = fmt.tprintf("%.0f fps, %.1f ms", 1000 / speed.latest_ms, speed.latest_ms)
	}
	ui.panel(hud, ui.MARGIN * hud.scale, ui.MARGIN * hud.scale, {{text, .Body, ui.TEXT}})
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
	cache := &d.display.hud
	size: [2]c.int
	if !sdl3.GetRenderOutputSize(d.display.renderer, &size.x, &size.y) {
		return
	}

	sdl3.SetRenderDrawBlendMode(d.display.renderer, sdl3.BLENDMODE_BLEND)
	now := sdl3.GetTicksNS()
	// A new model fades in from the background.
	age := now - d.frame.loaded_ns
	if d.frame.loaded_ns != 0 && age < FADE_NS {
		alpha := u8(255 * (1 - f64(age) / FADE_NS))
		behind := ui.Color {
			BACKGROUND >> 16 & 0xFF,
			BACKGROUND >> 8 & 0xFF,
			BACKGROUND & 0xFF,
			alpha,
		}
		ui.fill(d.display.renderer, 0, 0, f32(size.x), f32(size.y), behind)
	}
	if cache.texture == nil || cache.size != size {
		sdl3.DestroyTexture(cache.texture)
		cache.texture = sdl3.CreateTexture(d.display.renderer, .ARGB8888, .TARGET, size.x, size.y)
		if cache.texture == nil {
			return
		}

		sdl3.SetTextureBlendMode(cache.texture, sdl3.BLENDMODE_BLEND_PREMULTIPLIED)
		cache.size, cache.drawn_ns = size, 0
	}
	inputs := Hud_Inputs {
		settings    = d.settings,
		quality     = d.quality,
		index       = d.content.index,
		anim_index  = d.playback.clip,
		toast_until = d.toast.until_ns if d.frame.now_ns < d.toast.until_ns else 0,
		loaded_ns   = d.frame.loaded_ns,
		flying      = is_flying(d),
		moving      = d.frame.moving,
		loading     = d.loading.loader.thread != nil,
		log_count   = logs.count() if d.settings.log else 0,
		picker      = d.picker.changes,
		anim_time   = d.playback.time if d.playback.paused || d.playback.drag == .Scrubbing else 0,
		anim_rate   = d.playback.rate,
		paused      = d.playback.paused,
	}
	if cache.drawn_ns == 0 || now - cache.drawn_ns >= REDRAW_NS || inputs != cache.shown {
		cache.drawn_ns, cache.shown = now, inputs
		sdl3.SetRenderTarget(d.display.renderer, cache.texture)
		sdl3.SetRenderDrawColor(d.display.renderer, 0, 0, 0, 0)
		sdl3.RenderClear(d.display.renderer)
		draw_panels(d, f32(size.x), f32(size.y))
		sdl3.SetRenderTarget(d.display.renderer, nil)
	}
	sdl3.RenderTexture(d.display.renderer, cache.texture, nil, nil)
}

@(private = "file")
draw_panels :: proc(d: ^State, width, height: f32) {
	hud := ui.Canvas {
		renderer = d.display.renderer,
		fonts    = &d.display.fonts,
		width    = width,
		height   = height,
	}

	hud.scale = overlay_scale(d.display.window, width, height)
	hud.roomy = width >= ROOMY.x * hud.scale && height >= ROOMY.y * hud.scale
	help: ui.Help_Layout
	if d.settings.help {
		help, hud.scale = ui.fit_help(width, height, hud.scale)
	}

	ui.fonts_scale(&d.display.fonts, hud.scale)
	toast_bottom := TOAST_BOTTOM * hud.scale
	d.playback.area, d.playback.bar = {}, {}
	if d.content.model.draws > 0 && !d.settings.help {
		switch d.settings.overlay {
		case .Full:
			draw_state_panel(&hud, d)
			if !d.picker.open {
				draw_model_panel(&hud, d)
			}
			if !d.picker.open && !d.settings.log {
				draw_pace_panel(&hud, d)
				draw_hints(&hud, is_flying(d))
				if d.playback.clips > 0 {
					below := hints_height(&hud) + ui.MARGIN * hud.scale
					beside := (PACE_WIDTH + 2 * ui.MARGIN) * hud.scale
					reach := draw_timeline(&hud, d, below, beside)
					toast_bottom = max(toast_bottom, reach + ui.MARGIN * hud.scale)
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
		toast_bottom = ui.draw_log(&hud) + 2 * ui.MARGIN * hud.scale
	}

	message := string(d.toast.buffer[:d.toast.length]) if d.frame.now_ns < d.toast.until_ns else ""
	// A load says so for as long as it takes.
	if message == "" && d.loading.loader.thread != nil {
		dots := "..."
		message = fmt.tprintf(
			"loading %s %s",
			content.model_name(d.loading.loader.request.path),
			dots[:1 + d.frame.now_ns / 300_000_000 % 3],
		)
	}
	if message != "" {
		line := [1]ui.Line{{message, .Body, ui.TEXT}}
		size := ui.lines_size(&hud, line[:])
		x := max(0, (width - size.x) / 2)
		ui.panel(&hud, x, height - toast_bottom - size.y, line[:])
	}
	if d.settings.help {
		ui.draw_help(&hud, help)
	}
}
