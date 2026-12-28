# Terminal mode

`--terminal` draws the picture on standard output instead of in a window. This page covers
starting it, how a display protocol is chosen, how frames reach the screen, input, and
capturing the output. All options are listed in [command-line.md](command-line.md).

- [Starting](#starting)
- [Display protocols](#display-protocols)
- [Frame size](#frame-size)
- [Glyph modes](#glyph-modes)
- [What is sent, and when](#what-is-sent-and-when)
- [Input](#input)
- [tmux](#tmux)
- [Leaving and the summary](#leaving-and-the-summary)
- [Capturing output](#capturing-output)
- [Checking resize by hand](#checking-resize-by-hand)

## Starting

```sh
just run-terminal                                  # the built-in scene
just run-terminal-gltf assets/models/Duck.glb
./bin/raster --terminal --gltf model.glb --glyphs braille --fps 30
```

Without `--gltf`, terminal mode shows a built-in scene rather than the first model in
`assets/models`. Run from the repository root, where `assets/` is.

The picture is drawn on the alternate screen with the cursor hidden, so the shell's
contents come back on exit. There is no overlay, and warnings are held back until the
terminal is restored, so that nothing prints over the picture.

## Display protocols

The first of these that applies decides the protocol:

1. `--term-protocol`
2. `RASTER_TERM_PROTOCOL`
3. `TERM_PROGRAM`: `iTerm.app` and `vscode` use `iterm2`; `WezTerm`, `ghostty`, `kitty`,
   `Contour` and `Rio` use `kitty`
4. `TERM`: a name containing `kitty`, `ghostty` or `wezterm` uses `kitty`, one containing
   `iterm` uses `iterm2`, one containing `sixel` or `mlterm` uses `sixel`
5. When nothing above matched and standard input is a terminal, the terminal is asked
   whether it supports kitty graphics, with 100 ms to answer
6. Otherwise `unicode`

The only values accepted by the option and the variable are `kitty`, `iterm2`, `sixel`
and `unicode`.

| Protocol | How pixels travel |
|---|---|
| `kitty` | Raw RGB in POSIX shared memory, or base64 PNG in chunks of 4096 characters |
| `iterm2` | OSC 1337 inline PNG |
| `sixel` | A palette of up to 256 colours chosen by median cut, ordered dithering, run-length encoded six-row bands |
| `unicode` | Block or braille characters with 24-bit foreground and background colours |

Shared memory is used when all of these hold: the protocol is `kitty`, the program is not
under tmux, standard input is a terminal, and the terminal loads a one-pixel test image
from shared memory, which only one on the same machine can. Over SSH, for instance, the
images travel as PNG. If shared memory stops working during a run, the run continues with
PNG and logs a warning.

The Sixel palette is kept for 30 frames, or until the picture changes size.

If an image cannot be encoded, that frame is drawn with characters and a warning is
logged.

## Frame size

The size follows the terminal and is checked continuously, so a resize refits the picture.
The last row is left free, because writing its last cell would scroll the screen. The
height to width ratio of a cell is measured from the window's pixel size when the terminal
reports it (kept within 1.2 to 3.5), and taken as 2 otherwise. Until you move the camera,
the view is also reframed for the new shape.

| Protocol | Full size of a frame |
|---|---|
| `kitty`, `iterm2` | The pixels of the cells used, at most 3840x2160 in total, so the image is as sharp as in the window |
| `kitty`, `iterm2` without a reported pixel size | As for characters |
| `unicode`, `sixel` | About four pixels across each cell, at most 480,000 pixels in total |

Kitty and iTerm2 images are stretched over their cells. A Sixel image is shown pixel for
pixel, so it does not necessarily fill the terminal.

While the picture moves and frames take too long for the frame rate, they are drawn
smaller and stretched to fit. A kitty terminal fed through shared memory stays at 70
percent of each side or more, unless that would give less than half the frame rate asked
for; other kitty, iTerm2 and character output may go down to 50 percent. Sixel output is
never scaled down, and `--fixed-resolution` turns scaling off. Time spent writing to the
terminal does not count, so a slow connection does not lower the resolution.

A view at rest for 150 ms is drawn once at full size. Edges are anti-aliased in image
protocols unless `--no-antialias` is given. `--supersample` adds a frame with four
samples per pixel to a resting view, only for image protocols, frames of at most
3840x2160 pixels and models that are not animating; see
[rendering.md](rendering.md) for what it improves.

`--fps` caps the frame rate (60 by default, `0` removes the cap).

## Glyph modes

`--glyphs` picks the characters of the `unicode` protocol, and `G` cycles through them
while running (quadrant, braille, half).

| `--glyphs` | Sub-pixels per cell | Notes |
|---|---|---|
| `quad` (default) | 2x2 | Quadrant blocks, with the best two-colour split of each cell |
| `braille` | 2x4 | Finest detail, with a dotted look |
| `half` | 1x2 | Only space and `▀`; use it if your font leaves seams between block glyphs |

Each sub-pixel is an average, in linear light, of the pixels it covers.

## What is sent, and when

A frame is drawn only when something changes: input, a resize, a playing animation, or the
full-size pass after movement stops. A resting, non-animating view sends nothing. With
`--frames` set, frames are drawn continuously until the count is reached.

With `unicode`, only the cells whose glyph or colours changed are rewritten; a change of
glyph mode or of the number of rows or columns redraws everything. The image protocols
send the whole image for every frame drawn.

In WezTerm, Ghostty, kitty and iTerm2, recognised by `TERM_PROGRAM` or `TERM`, each frame
is wrapped in synchronized output (mode 2026), so it appears all at once.

## Input

The camera moves and keeps its direction: there is no orbiting or turning in the terminal.

| Input | Effect |
|---|---|
| `W` `S`, up and down arrows | Forward, back |
| `A` `D`, left and right arrows | Left, right |
| `E`, `Q` | Up, down |
| Mouse wheel | Forward and back, twice the step of a key |
| `G` | Next glyph mode |
| `Tab` | Next animation clip |
| `Esc`, `Ctrl-C` | Quit |

The speed is proportional to the distance to what the camera looks at, so a step stays
small relative to a model of any scale. Keys and mouse work only when standard input is a
terminal.

### Holding a key

When the protocol is `kitty`, the program is not under tmux and standard input is a
terminal, it asks for the kitty keyboard protocol. If the terminal supports it, key
releases are reported, and the camera moves smoothly for as long as a movement key is
held. Losing focus lets go of all keys.

Otherwise the camera moves one step for each key press the terminal sends, so holding a
key moves at the terminal's key repeat rate.

## tmux

When `TMUX` is set, every frame, characters included, is wrapped in tmux's passthrough
sequence, so tmux has to allow it:

```sh
tmux set -g allow-passthrough on
```

tmux sets its own `TERM` and `TERM_PROGRAM`, which usually leads to `unicode`; choose the
outer terminal's protocol with `--term-protocol`. Under tmux, shared memory and key
release reporting are not used.

## Leaving and the summary

`Esc` or `Ctrl-C` removes the image and restores the terminal. Warnings held back during
the run are printed, then a summary on standard error:

```text
raster-odin: presented 412 frames (58.7 fps), lowest render size 1344x756
```

With `--supersample` a second line counts the supersampled frames. If the program is
killed and leaves the terminal in raw mode or without a cursor, run `reset`.

## Capturing output

When standard output is not a terminal, the grid is 80x24 cells, and a frame is drawn at
320x184 pixels. For captures that do not depend on the terminal you run them from, name
the protocol, take input away and leave `TMUX` unset:

```sh
env -u TMUX ./bin/raster --terminal --term-protocol unicode \
    --gltf assets/models/DamagedHelmet.glb --frames 1 </dev/null >/tmp/frame.ansi
just tools ansi-to-png /tmp/frame.ansi /tmp/frame.png 4
```

Without `--frames` the program does not exit by itself. `ansi-to-png` reads character
output only (all three glyph modes), not images. The last argument is the scale, 4 by
default: each cell becomes `2 * scale` by `4 * scale` pixels.

The automated check, `just terminal-check [MODEL]`, drives all four protocols in a
pseudo-terminal; see [development.md](development.md).

## Checking resize by hand

1. Run `just run-terminal-gltf assets/models/DamagedHelmet.glb`.
2. Make the terminal narrower, wider, then shorter. The picture refits and recentres
   without stretching, and nothing is left over from the previous size.
3. Shrink it to about 24x8 and grow it again. The picture is coarse but whole, then fully
   redrawn, and keys still respond.
4. Stop. Output goes quiet, and resumes on the next key.

For problems with what a terminal shows, see [troubleshooting.md](troubleshooting.md).
