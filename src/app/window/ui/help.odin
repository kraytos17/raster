package ui

// Every control of the window, laid out as large as fits.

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

draw_help :: proc(canvas: ^Canvas, layout: Help_Layout) {
	s := canvas.scale
	size := layout.size * s
	x, y := (canvas.width - size.x) / 2, (canvas.height - size.y) / 2
	fill(canvas.renderer, 0, 0, canvas.width, canvas.height, {0, 0, 0, 140})
	rounded_rect(canvas.renderer, x, y, size.x, size.y, RADIUS * s, {18, 21, 29, 244})
	for column in 0 ..< layout.columns {
		left := x + (2 * PAD + f32(column) * (HELP_COLUMN + HELP_GAP)) * s
		line := y + 2 * PAD * s
		for section in HELP[layout.first[column]:layout.first[column + 1]] {
			draw_text(canvas.fonts, .Body, left, line, section.name, ACCENT)
			line += HELP_ROW * s
			for row in section.rows {
				draw_text(canvas.fonts, .Body, left, line, row[0], TEXT)
				draw_text(canvas.fonts, .Body, left + HELP_KEYS * s, line, row[1], DIM)
				line += HELP_ROW * s
			}
			line += HELP_ROW * s
		}
	}
}
