package tty

import "core:math"
import "core:strings"
import executors "src:executor"
import "src:framebuffer"
import "src:logs"
import "src:term/caps"
import "src:term/cells"
import "src:term/escape"
import "src:term/iterm2"
import "src:term/kitty"
import sixels "src:term/sixel"

// The size of the terminal in cells and the height to width ratio of a cell.
@(private)
Cell_Grid :: struct {
	cols, rows:     int,
	aspect:         f32,
	xpixel, ypixel: int, // size of the whole grid; 0 if the terminal does not say
}

// Most pixels rendered for an image protocol: a 4K screen.
@(private)
MAX_IMAGE_PIXELS :: 3840 * 2160

// The size to render at. Kitty and iTerm2 stretch an image over the cells it is
// given, so they get those cells' own pixels when the terminal reports them, and
// nothing is stretched. Otherwise the size follows the number of cells.
@(private)
render_size :: proc(protocol: caps.Protocol, grid: Cell_Grid) -> (width, height: int) {
	scaled := protocol == .Kitty || protocol == .ITerm2
	if !scaled || grid.xpixel <= 0 || grid.ypixel <= 0 {
		return cells.render_size(grid.cols, grid.rows, grid.aspect)
	}

	cols, rows := cells.grid(grid.cols, grid.rows)
	width = max(cols * grid.xpixel / max(grid.cols, 1), 32)
	height = max(rows * grid.ypixel / max(grid.rows, 1), 24)
	if width * height > MAX_IMAGE_PIXELS {
		shrink := math.sqrt(f64(MAX_IMAGE_PIXELS) / f64(width * height))
		width, height = int(f64(width) * shrink), int(f64(height) * shrink)
	}
	return width, height
}

@(private)
query_cell_grid :: proc() -> Cell_Grid {
	grid := Cell_Grid {
		cols   = 80,
		rows   = 24,
		aspect = 2,
	}

	size := query_terminal_size()
	if size.ok {
		grid.cols, grid.rows = size.cols, size.rows
		if size.xpixel > 0 && size.ypixel > 0 {
			measured := (f32(size.ypixel) / f32(size.rows)) / (f32(size.xpixel) / f32(size.cols))
			grid.aspect = clamp(measured, 1.2, 3.5)
			grid.xpixel, grid.ypixel = size.xpixel, size.ypixel
		}
	}
	return grid
}

Kitty_Output :: struct {
	shm:        kitty.Shm,
	use_shm:    bool,
	image_sent: bool,
}

ITerm2_Output :: struct {}

Sixel_Output :: struct {
	state: ^sixels.State,
}

// The image protocol in use; nil means cell glyphs.
Image_Output :: union {
	Kitty_Output,
	ITerm2_Output,
	Sixel_Output,
}

// The protocol frames are written in and the buffers that encoding reuses.
@(private)
Output :: struct {
	image:       Image_Output,
	pres:        cells.State,
	builder:     strings.Builder,
	png_buf:     [dynamic]byte,
	png_pixels:  [dynamic]byte,
	sync_output: bool,
	wrap_tmux:   bool,
}

@(private)
output_protocol :: proc(out: ^Output) -> caps.Protocol {
	switch _ in out.image {
	case Kitty_Output:
		return .Kitty
	case ITerm2_Output:
		return .ITerm2
	case Sixel_Output:
		return .Sixel
	case nil:
		return .Unicode
	}
	return .Unicode
}

@(private)
output_init :: proc(out: ^Output, protocol: caps.Protocol, use_shm := false) {
	out.png_buf = make([dynamic]byte, 0)
	out.png_pixels = make([dynamic]byte, 0)
	out.builder = strings.builder_make()
	out.pres = cells.init()
	switch protocol {
	case .Kitty:
		out.image = Kitty_Output {
			use_shm = use_shm,
		}
	case .ITerm2:
		out.image = ITerm2_Output{}
	case .Sixel:
		out.image = Sixel_Output {
			state = sixels.init(),
		}
	case .Unicode:
	}
}

@(private)
output_destroy :: proc(out: ^Output) {
	switch &variant in &out.image {
	case Kitty_Output:
		kitty.shm_destroy(&variant.shm)
	case Sixel_Output:
		sixels.destroy(variant.state)
	case ITerm2_Output, nil:
	}

	cells.destroy(&out.pres)
	delete(out.png_buf)
	delete(out.png_pixels)
	strings.builder_destroy(&out.builder)
}

// Appends the frame to out.builder, falling back to cell glyphs when an image
// cannot be encoded.
@(private)
encode_frame :: proc(
	out: ^Output,
	frame: ^framebuffer.Framebuffer,
	grid: Cell_Grid,
	glyphs: cells.Mode,
	executor: ^executors.Executor,
	full_width, full_height: int,
) {
	if out.image == nil {
		cells.encode(
			&out.pres,
			frame,
			grid.cols,
			grid.rows,
			grid.aspect,
			glyphs,
			&out.builder,
			executor,
			full_width,
			full_height,
		)
		return
	}

	rect := cells.fit(full_width, full_height, grid.cols, grid.rows, grid.aspect, 1, 1)
	encoded_image := false
	switch &variant in &out.image {
	case Kitty_Output:
		if variant.use_shm {
			if variant.image_sent {
				kitty.delete_frame(&out.builder, 1)
			}
			encoded_image = kitty.shm_encode_frame(
				&out.builder,
				&variant.shm,
				frame.color,
				frame.width,
				frame.height,
				rect,
			)

			variant.image_sent |= encoded_image
			variant.use_shm = encoded_image
			if !encoded_image {
				logs.warn(
					.Terminal,
					"shared memory stopped working, images are sent as PNG from here on, slower",
				)
			}
		}
		if encoded_image {
			break
		}
		if framebuffer.encode_png_into(
			frame,
			frame.width,
			frame.height,
			&out.png_buf,
			&out.png_pixels,
		) {
			if variant.image_sent {
				kitty.delete_frame(&out.builder, 1)
			}

			kitty.encode_frame(&out.builder, out.png_buf[:], 1, frame.width, frame.height, rect)
			variant.image_sent = true
			encoded_image = true
		}
	case ITerm2_Output:
		if framebuffer.encode_png_into(
			frame,
			frame.width,
			frame.height,
			&out.png_buf,
			&out.png_pixels,
		) {
			iterm2.encode_frame(&out.builder, out.png_buf[:], rect)
			encoded_image = true
		}
	case Sixel_Output:
		escape.move_cursor(&out.builder, rect.x, rect.y)
		encoded_image = sixels.encode_frame(
			&out.builder,
			frame,
			frame.width,
			frame.height,
			variant.state,
			executor,
		)
	case nil:
	}
	if !encoded_image {
		logs.warn(
			.Terminal,
			"a %dx%d image cannot be encoded for %v, drawn as characters",
			frame.width,
			frame.height,
			output_protocol(out),
		)
		switch &variant in &out.image {
		case Kitty_Output:
			if variant.image_sent {
				kitty.delete_frame(&out.builder, 1)
				variant.image_sent = false
			}
		case ITerm2_Output, Sixel_Output, nil:
		}

		// The presenter remembers the last glyph frame; without a reset it
		// would skip cells it believes are already on screen.
		cells.reset(&out.pres)
		cells.encode(
			&out.pres,
			frame,
			grid.cols,
			grid.rows,
			grid.aspect,
			glyphs,
			&out.builder,
			executor,
			full_width,
			full_height,
		)
	}
}
