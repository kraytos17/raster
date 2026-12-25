package main

import "core:fmt"
import "core:strings"
import "src:memory"
import "src:presenter"
import "src:render/tiled"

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
Terminal_Output :: struct {
	protocol:    presenter.Term_Protocol,
	wrap_tmux:   bool,
	sync_output: bool,
	use_shm:     bool,
	image_sent:  bool,
	shm:         presenter.Kitty_Shm,
	sixel:       ^presenter.Sixel_State,
	pres:        presenter.Presenter,
	builder:     strings.Builder,
}

@(private)
terminal_output_init :: proc(out: ^Terminal_Output) {
	out.sixel = presenter.sixel_state_init()
	out.builder = strings.builder_make()
	out.pres = presenter.presenter_init()
}

@(private)
terminal_output_destroy :: proc(out: ^Terminal_Output) {
	presenter.presenter_destroy(&out.pres)
	strings.builder_destroy(&out.builder)
	presenter.sixel_state_destroy(out.sixel)
	presenter.kitty_shm_destroy(&out.shm)
}

// Appends the frame to out.builder, falling back to cell glyphs when an image
// cannot be encoded.
@(private)
encode_terminal_frame :: proc(
	out: ^Terminal_Output,
	frame: ^memory.Framebuffer,
	grid: Cell_Grid,
	glyphs: presenter.Glyph_Mode,
	executor: ^tiled.Tile_Executor,
	full_width, full_height: int,
) {
	if out.protocol == .Unicode {
		presenter.encode_frame(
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
		origin_c, origin_r, used_c, used_r := presenter.presenter_fit(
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
					presenter.kitty_delete_frame(&out.builder, 1)
				}
				encoded_image = presenter.kitty_shm_encode_frame(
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

			png_bytes, png_ok := presenter.encode_fb_png(frame, frame.width, frame.height)
			if png_ok {
				if out.image_sent {
					presenter.kitty_delete_frame(&out.builder, 1)
				}

				presenter.kitty_encode_frame(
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
			png_bytes, png_ok := presenter.encode_fb_png(frame, frame.width, frame.height)
			if png_ok {
				presenter.iterm2_encode_frame(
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
			encoded_image = presenter.sixel_encode_frame(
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
			presenter.encode_frame(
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
