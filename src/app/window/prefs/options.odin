package prefs

// What can be chosen in the window.

import "src:resolution"

View_Mode :: enum {
	Final,
	Clay,
	Albedo,
	Normals,
	Roughness_Metal,
	Wireframe,
	Depth,
}

VIEW_NAMES := [View_Mode]string {
	.Final           = "final render",
	.Clay            = "clay: lighting only",
	.Albedo          = "albedo",
	.Normals         = "normals",
	.Roughness_Metal = "roughness (green) + metal (blue)",
	.Wireframe       = "wireframe",
	.Depth           = "depth",
}

// What can be switched on and off by hand, in the order of the settings file.
Toggle :: enum u8 {
	Floor,
	Soft_Shadows,
	Environment, // image-based lighting
	Occlusion, // ambient occlusion
	Bloom,
	Antialias,
	Supersample,
	Turntable,
}

Toggles :: bit_set[Toggle;u8]

Toggle_Info :: struct {
	key:   string, // as the settings file keeps it
	label: string, // in a toast
}

@(rodata)
TOGGLES := [Toggle]Toggle_Info {
	.Floor        = {"floor", "floor"},
	.Soft_Shadows = {"soft_shadows", "soft shadows"},
	.Environment  = {"environment", "environment lighting"},
	.Occlusion    = {"occlusion", "ambient occlusion"},
	.Bloom        = {"bloom", "bloom"},
	.Antialias    = {"antialias", "anti-aliasing"},
	.Supersample  = {"supersample", "4x supersampling at rest"},
	.Turntable    = {"turntable", "turntable"},
}

// What M goes through: a frame rate to lower the render size for, or a size.
Quality :: enum {
	Sharp_30,
	Smooth_60,
	Fastest_120,
	Half,
	Third,
	Full,
}

Quality_Info :: struct {
	name:     string, // as the settings file keeps it
	fps:      int, // 0 for the fixed `scale`
	coarsest: int, // level of resolution.SCALES it may go down to
	scale:    f32, // per side
}

// Any scaling visibly softens the picture, so by default a moving view gives up frame
// rate first.
@(rodata)
QUALITIES := [Quality]Quality_Info {
	.Sharp_30 = {name = "sharp, 30 fps", fps = 30, coarsest = resolution.SHARP_LEVEL},
	.Smooth_60 = {name = "smooth, 60 fps", fps = 60, coarsest = len(resolution.SCALES) - 1},
	.Fastest_120 = {name = "fastest, 120 fps", fps = 120, coarsest = len(resolution.SCALES) - 1},
	.Half = {name = "fixed 50%", scale = 0.5},
	.Third = {name = "fixed 35%", scale = 0.35},
	.Full = {name = "always full", scale = 1},
}

// How much of the overlay is shown.
Overlay :: enum {
	Full,
	Compact, // the frame rate alone
	Off,
}
