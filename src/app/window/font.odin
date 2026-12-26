package window

// The overlay's text, drawn with SDL_ttf from fonts built into the program.

import "core:c"
import "core:math"
import "vendor:sdl3"
import "vendor:sdl3/ttf"

@(private = "file")
REGULAR := #load("../../../assets/fonts/JetBrainsMono-Regular.ttf")

@(private = "file")
BOLD := #load("../../../assets/fonts/JetBrainsMono-Bold.ttf")

@(private)
Role :: enum {
	Title,
	Body,
	Small,
}

// Point sizes at a display scale of 1.
@(private = "file", rodata)
SIZES := [Role]f32 {
	.Title = 17,
	.Body  = 14,
	.Small = 12,
}

@(private)
Fonts :: struct {
	engine: ^ttf.TextEngine,
	faces:  [Role]^ttf.Font,
	scale:  f32, // the faces are sized for
}

// ttf.Init must have succeeded. False leaves the reason in sdl3.GetError;
// fonts_destroy frees whatever was opened either way.
@(private)
fonts_init :: proc(fonts: ^Fonts, renderer: ^sdl3.Renderer) -> bool {
	fonts.engine = ttf.CreateRendererTextEngine(renderer)
	if fonts.engine == nil {
		return false
	}
	for &face, role in fonts.faces {
		data := BOLD if role == .Title else REGULAR
		stream := sdl3.IOFromConstMem(raw_data(data), len(data))
		if stream == nil {
			return false
		}

		face = ttf.OpenFontIO(stream, true, SIZES[role])
		if face == nil {
			return false
		}
	}

	fonts.scale = 1
	return true
}

@(private)
fonts_destroy :: proc(fonts: ^Fonts) {
	for face in fonts.faces {
		if face != nil {
			ttf.CloseFont(face)
		}
	}
	if fonts.engine != nil {
		ttf.DestroyRendererTextEngine(fonts.engine)
	}
}

@(private)
fonts_scale :: proc(fonts: ^Fonts, scale: f32) {
	if fonts.scale == scale {
		return
	}
	for face, role in fonts.faces {
		ttf.SetFontSize(face, math.round(SIZES[role] * scale))
	}
	fonts.scale = scale
}

@(private)
text_size :: proc(fonts: ^Fonts, role: Role, value: string) -> [2]f32 {
	face := fonts.faces[role]
	width, height: c.int
	// A zero length would mean a terminated string.
	if value == "" || !ttf.GetStringSize(face, raw_data(value), len(value), &width, &height) {
		return {0, f32(ttf.GetFontHeight(face))}
	}
	return {f32(width), f32(height)}
}

@(private)
draw_text :: proc(fonts: ^Fonts, role: Role, x, y: f32, value: string, color: Color) {
	if value == "" {
		return
	}

	text := ttf.CreateText(fonts.engine, fonts.faces[role], raw_data(value), len(value))
	if text == nil {
		return
	}

	defer ttf.DestroyText(text)
	ttf.SetTextColor(text, color.r, color.g, color.b, color.a)
	// Glyphs stay sharp only on whole pixels.
	ttf.DrawRendererText(text, math.round(x), math.round(y))
}
