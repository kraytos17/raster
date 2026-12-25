package normalmap

// The bundled tangent-space normal map of the PBR demo material: a hammered
// relief of two superimposed sine products (so minified mip levels stay
// interesting), encoded as normalize(-dh/du, -dh/dv, 1) mapped to [0, 255].

import "core:fmt"
import "core:math"
import "src:tools/output"

@(private = "file")
NORMAL_SIZE :: 64

@(private = "file")
Wave :: struct {
	frequency: f64, // cycles across the texture
	amplitude: f64,
	phase:     f64,
}

@(private = "file", rodata)
WAVES := [?]Wave{{4.0, 1.0, 0.0}, {9.0, 0.45, 1.3}}


generate :: proc(dir: string) -> bool {
	output.make_output_dir(dir) or_return
	pixels := make([][4]u8, NORMAL_SIZE * NORMAL_SIZE, context.temp_allocator)
	for row in 0 ..< NORMAL_SIZE {
		v := (f64(row) + 0.5) / NORMAL_SIZE
		for column in 0 ..< NORMAL_SIZE {
			u := (f64(column) + 0.5) / NORMAL_SIZE
			slope_u, slope_v := relief_slope(u, v)
			length := math.sqrt(slope_u * slope_u + slope_v * slope_v + 1.0)
			pixels[row * NORMAL_SIZE + column] = {
				snorm_byte(1.0 / length),
				snorm_byte(-slope_v / length),
				snorm_byte(-slope_u / length),
				255,
			}
		}
	}

	path := output.output_path(dir, "pbr_normal.tga")
	output.write_tga(path, NORMAL_SIZE, pixels) or_return
	fmt.printfln("wrote %s (%dx%d RGBA)", path, NORMAL_SIZE, NORMAL_SIZE)
	return true
}

// Height derivatives per texel at `u`, `v`, computed analytically.
@(private = "file")
relief_slope :: proc(u, v: f64) -> (du, dv: f64) {
	for wave in WAVES {
		angle_u := 2.0 * math.PI * wave.frequency * u + wave.phase
		angle_v := 2.0 * math.PI * wave.frequency * v
		scale := wave.amplitude * 2.0 * math.PI * wave.frequency
		du += scale * math.cos(angle_u) * math.sin(angle_v)
		dv += scale * math.sin(angle_u) * math.cos(angle_v)
	}
	return du / NORMAL_SIZE, dv / NORMAL_SIZE
}

// Maps a [-1, 1] normal component to a byte, half up.
@(private = "file")
snorm_byte :: proc(value: f64) -> u8 {
	return u8(min(255, math.floor(clamp(value, -1, 1) * 127.5 + 128.0)))
}
