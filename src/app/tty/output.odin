package tty

import "core:fmt"
import "core:strings"
import executors "src:executor"
import "src:framebuffer"
import "src:term/caps"
import "src:term/cells"
import "src:term/iterm2"
import "src:term/kitty"
import sixels "src:term/sixel"

// The size of the terminal in cells and the height to width ratio of a cell.
@(private)
Cell_Grid :: struct {
	cols, rows: int,
	aspect:     f32,
}

@(private)
query_cell_grid :: proc() -> Cell_Grid {
	grid := Cell_Grid{80, 24, 2}
	size := query_terminal_size()
	if size.ok {
		grid.cols, grid.rows = size.cols, size.rows
		if size.xpixel > 0 && size.ypixel > 0 {
			measured := (f32(size.ypixel) / f32(size.rows)) / (f32(size.xpixel) / f32(size.cols))
			grid.aspect = clamp(measured, 1.2, 3.5)
		}
	}
	return grid
}

// The protocol frames are written in and the buffers that encoding reuses.
@(private)
Output :: struct {
	protocol:    caps.Protocol,
	wrap_tmux:   bool,
	sync_output: bool,
	use_shm:     bool,
	image_sent:  bool,
	shm:         kitty.Shm,
	sixel:       ^sixels.State,
	pres:        cells.State,
	builder:     strings.Builder,
}

@(private)
output_init :: proc(out: ^Output) {
	out.sixel = sixels.init()
	out.builder = strings.builder_make()
	out.pres = cells.init()
}

@(private)
output_destroy :: proc(out: ^Output) {
	cells.destroy(&out.pres)
	strings.builder_destroy(&out.builder)
	sixels.destroy(out.sixel)
	kitty.shm_destroy(&out.shm)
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
	if out.protocol == .Unicode {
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
	} else {
		origin_c, origin_r, used_c, used_r := cells.fit(
			full_width,
			full_height,
			grid.cols,
			grid.rows,
			grid.aspect,
			1,
			1,
		)

		encoded_image := false
		switch out.protocol {
		case .Kitty:
			if out.use_shm {
				if out.image_sent {
					kitty.delete_frame(&out.builder, 1)
				}
				encoded_image = kitty.shm_encode_frame(
					&out.builder,
					&out.shm,
					frame.color,
					frame.width,
					frame.height,
					used_c,
					used_r,
					origin_c,
					origin_r,
				)

				out.image_sent |= encoded_image
				out.use_shm = encoded_image
			}
			if encoded_image {
				break
			}

			png_bytes, png_ok := framebuffer.encode_png(frame, frame.width, frame.height)
			if png_ok {
				if out.image_sent {
					kitty.delete_frame(&out.builder, 1)
				}

				kitty.encode_frame(
					&out.builder,
					png_bytes[:],
					1,
					frame.width,
					frame.height,
					used_c,
					used_r,
					origin_c,
					origin_r,
				)

				delete(png_bytes)
				out.image_sent = true
				encoded_image = true
			}
		case .ITerm2:
			png_bytes, png_ok := framebuffer.encode_png(frame, frame.width, frame.height)
			if png_ok {
				iterm2.encode_frame(
					&out.builder,
					png_bytes[:],
					used_c,
					used_r,
					origin_c,
					origin_r,
				)

				delete(png_bytes)
				encoded_image = true
			}
		case .Sixel:
			fmt.sbprintf(&out.builder, "\x1b[%d;%dH", origin_r + 1, origin_c + 1)
			encoded_image = sixels.encode_frame(
				&out.builder,
				frame,
				frame.width,
				frame.height,
				out.sixel,
				executor,
			)
		case .Unicode:
		}
		if !encoded_image {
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
}
