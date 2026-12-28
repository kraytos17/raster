# Troubleshooting

This page lists common problems, their causes and what to do.

## Start with the log

Every run writes a log file that says what it did and why something failed. `just log`
shows the newest; the files are in `raster-odin/logs` in your state directory
(`~/.local/state` by default, or `XDG_STATE_HOME`). In the window, `J` shows the latest
messages. [The command line page](command-line.md) describes the levels and options.

## Building and starting

| Symptom | Cause | Fix |
|---|---|---|
| `missing libSDL3_ttf runtime`, or another `missing ...` from `just doctor` | A [requirement](building.md#requirements) is not installed | Install your distribution's package |
| `missing basis-universal` although it is installed | `just doctor` only looks for `/usr/lib/libbasisu_encoder.a` | Check where your distribution puts it; the build links `libbasisu_encoder.a` from the linker's search path |
| `Illegal instruction` | The binary was built for a newer CPU, such as with `x86-64-v4`, or the CPU lacks AVX2 | Rebuild with plain `just build`. A CPU without AVX2 is not supported |
| `could not load assets/...` | The program was not run from the repository root | Run it from there |
| Only a test sphere, or few models | The sample assets are not downloaded | [Download them](assets.md#downloading) |
| A model fails with `UnsupportedGltf` | The file requires something the loader does not have | See [what is rejected](gltf.md) |
| `xkbcommon: ERROR: [XKB-679] No Compose file for locale "xx_YY.ISO8859-1"` | The locale has no codeset, such as `LANG=en_IN` | The program adds `.UTF-8` for itself. To fix it for every application, set the UTF-8 form, for example `sudo localectl set-locale LANG=en_IN.UTF-8`, check your desktop's locale settings and log in again |

## The picture

| Symptom | Cause | Fix |
|---|---|---|
| Nothing but the grey backdrop where a surface should be | You are behind a one-sided surface, for instance flying through a wall. Its back faces are not drawn. Only flat models, whose triangles all face one way, are shown from both sides | Look from the front, or mark the material `doubleSided` in the file. `R` resets the view |
| Less sharp while moving, in heavy scenes | The window renders at a lower resolution to hold the frame rate, and sharpens once the view rests | `M` changes the quality, up to a setting that always renders at full size; see [the viewer](viewer.md) |

## Speed

| Symptom | Cause | Fix |
|---|---|---|
| Frames are slow | Cost grows mostly with the number of pixels | Use a smaller window or `--size`, `--no-antialias` or `--hard-shadows`, and leave `--fixed-resolution` off. A `just dev` build is several times slower than `just build` |
| The frame rate is below the one chosen, such as 45 for 60 on a 90 Hz display | Each moving picture stays on screen for a whole number of display refreshes; the overlay says what is shown | Expected. `M` picks another target |
| Stutter, or speed that drops after a while | The CPU is slowed by heat. When that keeps the frame rate down, the log warns once, with the temperature (on Linux, where the system reports throttling) | Improve cooling, or choose another quality with `M` |

[Performance](performance.md) explains what costs time.

## The terminal

| Symptom | Cause | Fix |
|---|---|---|
| The terminal is left in a bad state: no cursor, no echo | The process was killed outright, so it could not restore the terminal | Run `reset` |
| The image is garbled or missing | The detected protocol does not suit the terminal | Force `--term-protocol unicode` |
| Thin seams or slivers between characters | The font draws block glyphs imprecisely | Press `G` or use `--glyphs half`, which needs the least from the font |

Protocols and glyph modes are described in [terminal mode](terminal.md).
