package envmap

import equirect "src:environment/panorama"
import "src:vmath"
// The studio that lights models by default: softboxes in a dark room, as .hdr files,
// since the boxes are several times brighter than white.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import environments "src:environment"
import "src:tools/output"

@(private = "file")
Softbox :: struct {
	toward: Vec3d, // its middle, from the model
	half:   [2]f64, // half its width and height, at a distance of 1
	light:  Vec3d,
}

// The camera looks along -Z, a little from the right. The key light is where the sun
// of a scene without lights is, so that its highlight falls in the box.
@(private = "file", rodata)
SOFTBOXES := [?]Softbox {
	{{-0.10, 0.62, 0.78}, {0.55, 0.32}, {3.1, 2.95, 2.75}}, // key
	{{0.95, 0.20, 0.30}, {0.30, 0.75}, {0.8, 0.9, 1.1}}, // fill
	{{-0.85, 0.30, -0.45}, {0.13, 0.95}, {7.0, 7.4, 8.0}}, // rim, left
	{{0.80, 0.35, -0.65}, {0.10, 0.85}, {6.5, 6.2, 5.6}}, // rim, right
	{{0.0, 1.0, -0.25}, {0.70, 0.22}, {1.5, 1.55, 1.65}}, // overhead
}

@(private = "file")
EDGE :: 0.12 // how softly a box ends, as a share of its half size

@(private = "file")
ROOM_TOP :: Vec3d{0.13, 0.145, 0.17}

@(private = "file")
ROOM_SIDE :: Vec3d{0.17, 0.18, 0.20}

@(private = "file")
ROOM_FLOOR :: Vec3d{0.07, 0.07, 0.075}

@(private = "file")
studio_light :: proc(direction: Vec3d) -> (light: Vec3d) {
	y := direction.y
	light = linalg.lerp(ROOM_SIDE, ROOM_TOP if y > 0 else ROOM_FLOOR, math.pow(abs(y), 0.7))
	for box in SOFTBOXES {
		toward := linalg.normalize(box.toward)
		facing := linalg.dot(direction, toward)
		if facing <= 0 {
			continue
		}

		up := Vec3d{0, 0, -1} if abs(toward.y) > 0.9 else Vec3d{0, 1, 0}
		right := linalg.normalize(linalg.cross(up, toward))
		top := linalg.cross(toward, right)
		x := abs(linalg.dot(direction, right)) / facing / box.half.x
		z := abs(linalg.dot(direction, top)) / facing / box.half.y
		inside :: proc(at: f64) -> f64 {
			return 1 - math.smoothstep(f64(1 - EDGE), 1 + EDGE, at)
		}
		light += box.light * inside(x) * inside(z)
	}
	return light
}

@(private)
write_studio :: proc(dir: string) -> bool {
	SIZE :: equirect.SOURCE_SIZE
	TAPS :: 4
	texels := make([][4]f32, SIZE * SIZE, context.temp_allocator)
	for &texel, i in texels {
		sum: Vec3d
		for tap in 0 ..< TAPS * TAPS {
			u := (f64(i % SIZE) + (f64(tap % TAPS) + 0.5) / TAPS) / SIZE
			v := (f64(i / SIZE) + (f64(tap / TAPS) + 0.5) / TAPS) / SIZE
			sum += studio_light(vmath.octahedral_decode(u, v))
		}

		sum /= TAPS * TAPS
		texel = {f32(sum.r), f32(sum.g), f32(sum.b), 0}
	}

	source := environments.Float_Image{SIZE, SIZE, texels}
	irradiance, specular, err := equirect.light_maps(source, source)
	if err != .None {
		fmt.eprintln("tools: could not filter the studio:", err)
		return false
	}

	defer environments.destroy(&irradiance)
	defer environments.destroy(&specular)
	manifest := strings.builder_make(context.temp_allocator)
	strings.write_string(&manifest, "# Softboxes in a dark room, prefiltered.\n")
	strings.write_string(&manifest, "irradiance studio_irradiance.hdr\n")
	write_level(dir, "studio_irradiance.hdr", &irradiance, 0) or_return
	for level in 0 ..< len(specular.levels) {
		name := fmt.tprintf("studio_specular_%d.hdr", level)
		write_level(dir, name, &specular, level) or_return
		fmt.sbprintfln(&manifest, "specular_mip %s", name)
	}
	return output.write_file(output.output_path(dir, "studio.ibl"), manifest.buf[:])
}

// One level of a map, without its border.
@(private = "file")
write_level :: proc(dir, name: string, lighting: ^environments.Map, index: int) -> bool {
	level := lighting.levels[index]
	size, stride := int(level.width), int(level.stride)
	pixels := make([][3]f32, size * size, context.temp_allocator)
	for &pixel, i in pixels {
		pixel = lighting.texels[int(level.first) + (i / size + 1) * stride + i % size + 1].rgb
	}

	path := output.output_path(dir, name)
	output.write_hdr(path, size, size, pixels) or_return
	fmt.printfln("wrote %s (%dx%d)", path, size, size)
	return true
}
