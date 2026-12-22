package presenter

import "core:strings"
import "core:testing"
import "src:memory"

@(test)
test_sixel_encode_two_color_roundtrip :: proc(t: ^testing.T) {
	fb, err := memory.framebuffer_init(4, 2)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	copy(
		fb.color,
		[]u32 {
			0xFFFF0000,
			0xFFFF0000,
			0xFF0000FF,
			0xFF0000FF,
			0xFFFF0000,
			0xFF0000FF,
			0xFF0000FF,
			0xFFFF0000,
		},
	)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	state := sixel_state_init()
	defer sixel_state_destroy(state)
	testing.expect(t, sixel_encode_frame(&builder, &fb, 4, 2, state), "sixel encodes")
	out := strings.to_string(builder)
	testing.expect(t, strings.has_prefix(out, "\x1bPq\"1;1;4;2"), "sixel header")
	testing.expect(t, strings.has_suffix(out, "\x1b\\"), "sixel terminator")

	// Minimal decoder: palette defs + band chars.
	palette: map[int][3]int = make(map[int][3]int)
	defer delete(palette)
	pixels: [16][3]int
	px, py := 0, 0
	current := -1
	i := 0
	data := out[3:] // skip ESC P q
	for i < len(data) {
		ch := data[i]
		if ch == '"' {
			i += 1
			for i < len(data) && (data[i] == ';' || (data[i] >= '0' && data[i] <= '9')) {
				i += 1
			}
		} else if ch == '#' {
			j := i + 1
			num := 0
			for j < len(data) && data[j] >= '0' && data[j] <= '9' {
				num = num * 10 + int(data[j] - '0')
				j += 1
			}
			if j < len(data) && data[j] == ';' {
				// Color definition #idx;2;r;g;b (percent).
				vals: [4]int
				k := j + 1
				part_index := 0
				val := 0
				done := false
				for k <= len(data) && !done {
					if k == len(data) || data[k] == ';' || data[k] == '#' {
						if part_index < 4 {
							vals[part_index] = val
						}
						part_index += 1
						val = 0
						if k == len(data) || data[k] == '#' {
							done = true
							break
						}
						k += 1
						continue
					}
					val = val * 10 + int(data[k] - '0')
					k += 1
				}
				palette[num] = {
					(vals[1] * 255 + 50) / 100,
					(vals[2] * 255 + 50) / 100,
					(vals[3] * 255 + 50) / 100,
				}
				i = k
			} else {
				current = num
				i = j
			}
		} else if ch == '$' {
			px = 0
			i += 1
		} else if ch == '-' {
			py += 6
			px = 0
			i += 1
		} else if ch == '!' {
			j := i + 1
			count := 0
			for j < len(data) && data[j] >= '0' && data[j] <= '9' {
				count = count * 10 + int(data[j] - '0')
				j += 1
			}
			bits := int(data[j]) - 63
			for _ in 0 ..< count {
				for row in 0 ..< 6 {
					if (bits >> uint(row)) & 1 == 1 && py + row < 2 && px < 4 {
						pixels[(py + row) * 4 + px] = palette[current]
					}
				}
				px += 1
			}
			i = j + 1
		} else if ch >= 63 {
			bits := int(ch) - 63
			for row in 0 ..< 6 {
				if (bits >> uint(row)) & 1 == 1 && py + row < 2 && px < 4 {
					pixels[(py + row) * 4 + px] = palette[current]
				}
			}
			px += 1
			i += 1
		} else {
			i += 1
		}
	}

	expected := [8][3]int {
		{255, 0, 0},
		{255, 0, 0},
		{0, 0, 255},
		{0, 0, 255},
		{255, 0, 0},
		{0, 0, 255},
		{0, 0, 255},
		{255, 0, 0},
	}
	for idx in 0 ..< 8 {
		testing.expect_value(t, pixels[idx], expected[idx])
	}
}
