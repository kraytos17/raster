# Command line

This page is the reference for running `raster`: its options, the environment variables it
reads, its exit status, and the log it writes.

- [Options](#options)
- [Environment variables](#environment-variables)
- [Exit status](#exit-status)
- [Log](#log)

## Options

```text
raster [--terminal] [options]
```

The binary is `bin/raster`, run from the repository root. A value is always the next
argument (`--fps 30`, not `--fps=30`). When an option is repeated, the last one counts.
There is no `--help`.

| Option | Default | Applies to | Meaning |
|---|---|---|---|
| `--gltf PATH` | window: the first model; terminal: a built-in scene | both | Load a `.gltf` or `.glb` file. `builtin:sphere` is a built-in checkered sphere for trying pictures |
| `--variant NAME\|INDEX` | none selected | both, with a glTF model | Select a material variant by exact name or by index, from 0 |
| `--terminal` | off | | Draw in the terminal; see [terminal.md](terminal.md) |
| `--size WIDTHxHEIGHT` | 1280x720 | window | Window size in logical units, each side 32 to 8192. In the terminal the picture follows the terminal's size instead |
| `--fixed-resolution` | off | both | Never render below the output size |
| `--supersample` | off | terminal images | Four samples per pixel while the view rests. The window has its own setting ([viewer.md](viewer.md)) |
| `--no-antialias` | off | both | Leave edges jagged |
| `--hard-shadows` | off | both | Single-sample shadows on a fixed-size map |
| `--glyphs quad\|half\|braille` | `quad` | terminal | Characters used to draw |
| `--term-protocol kitty\|iterm2\|sixel\|unicode` | detected | terminal | Force a display protocol |
| `--fps N` | 60 | terminal | Frame rate cap, 0 or more; `0` removes it |
| `--frames N` | 0 | both | Exit after N frames, 0 or more; `0` means no limit |
| `--log LEVELS` | `warning` | both | What to print of the [log](#log) |
| `--log-file LEVELS` | `debug`, and whatever `--log` asks for | both | What to write to the log file; `off` for no file |
| `--log-path PATH` | a new file for each run | both | Write the log to this file |
| `--` | | | Skipped, so that `just run -- --frames 2` works. Options after it are still read |

An unknown argument, a missing or invalid value, or an unknown log level or area is
rejected with a message before anything starts. `--gltf` and `--variant` take whatever
follows them, even if it starts with `--`.

A run with `--frames` neither reads nor writes the window's saved settings, and `--size`,
`--hard-shadows` and `--no-antialias` apply to one run only; see [viewer.md](viewer.md).

## Environment variables

| Variable | Effect |
|---|---|
| `RASTER_WORKERS` | Number of rendering threads, at most 32. Unset, empty or `0`: one per CPU the process may use. A negative or non-numeric value is ignored with a warning |
| `RASTER_TERM_PROTOCOL` | As `--term-protocol`, which goes first. Read in terminal mode; any other non-empty value is an error |
| `RASTER_LOG` | As `--log` |
| `RASTER_LOG_FILE` | As `--log-file` |
| `RASTER_LOG_PATH` | As `--log-path` |
| `TERM_PROGRAM`, `TERM` | Detect the terminal's protocol and synchronized output |
| `TMUX` | Set: terminal output is wrapped for tmux |
| `LC_ALL`, `LC_CTYPE`, `LANG` | Window only: if the first one set names no character set (`en_IN`), `.UTF-8` is added for this process |
| `XDG_STATE_HOME` | Where log files go (default `~/.local/state`) |
| `XDG_CONFIG_HOME` | Where the window keeps its settings (default `~/.config`) |
| `XDG_CACHE_HOME` | Where simplified meshes are cached (default `~/.cache`) |

An empty `RASTER_LOG*` variable counts as unset, and an option goes before its variable.

The window's library, SDL, reads its own `SDL_*` variables; the log notes
`SDL_VIDEO_DRIVER`, `SDL_VIDEODRIVER` and `SDL_RENDER_DRIVER` when set. The benchmarks
have their own switches ([performance.md](performance.md)), and `ODIN_BIN` belongs to the
`just` recipes ([building.md](building.md)).

## Exit status

| Status | When |
|---|---|
| 0 | The program ran and ended normally |
| 1 | A rejected argument or variable, or a failure while starting or running. After a failed run the program names the log file |

A crash ends the process by its signal, with the usual core dump. A model named with
`--gltf` that cannot be loaded is a failure; without `--gltf`, the window tries the next
model.

## Log

Every run records what it does, and why something failed, in a file of its own. Warnings
and errors are also printed to standard error, and the window shows recent messages
([viewer.md](viewer.md)).

### Levels and areas

| Level | What it holds |
|---|---|
| `trace` | Every frame, pass or texture |
| `debug` | Reasons behind the levels above, and numbers once a second or once a load |
| `info` | What a person would tell about the run |
| `warning` | It goes on, but something is worse than it should be. `warn` is accepted too |
| `error` | Something asked for did not happen |
| `fatal` | The program ends now |
| `off` | Nothing |

The areas are `app`, `window`, `input`, `load`, `gltf`, `image`, `material`,
`environment`, `mesh`, `lod`, `render`, `shadow`, `scaler`, `terminal`, `machine` and
`sdl`.

A filter is a list separated by commas. A bare level covers every area not named, and may
appear once; `AREA=LEVEL` sets one area, once. Areas that neither covers keep the
default: `warning` for the terminal, `debug` for the file.

```sh
./bin/raster --log debug
./bin/raster --log render=trace
./bin/raster --log info,gltf=debug,sdl=off
```

Without `--log-file` or `RASTER_LOG_FILE`, the file takes `debug` and above, plus
anything more detailed that is printed. So `--log off` silences the terminal and still
writes the file.

### Line format

Printed lines are short, and warnings and errors are coloured when standard error is a
terminal that takes colour:

```text
raster-odin: warning: load: <message>
```

A file line has the seconds since the start, the level, the area, the thread, the frame,
the message, and the place in the source:

```text
    0.412903 DEBUG   gltf        loader            0  buffer 0: cannot read "models/a.bin": Not_Exist [doc.odin:181 resolve_buffers]
```

- A message is cut at about 2000 bytes, and control characters in it become spaces.
- A message repeated in a row is written once, then counted.
- The first lines record the arguments, the build, the machine and the working directory;
  at `debug`, also the variables that change behaviour. The last gives the run time and
  the number of errors and warnings.
- A crash (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGFPE`, `SIGABRT`, `SIGTRAP`) adds a final
  line to standard error and to the file, with the signal, thread and frame.
- In terminal mode, printed messages wait until the terminal is restored. Up to 16 KiB
  are kept; the program says how many further lines are only in the file.

### File, retention and size

The file is `raster-odin/logs/raster-YYYYMMDD-HHMMSSZ-PID.log` (UTC) in your state
directory, `~/.local/state` by default. `just log` opens the newest one.

- The newest 10 files are kept, this run's included.
- From 64 MiB on, a file takes only `info` and above.
- The file is readable and writable by you only. It holds file names and the program's
  arguments; check it before sharing.
- A file given with `--log-path` is overwritten, its directory has to exist, and no old
  files are removed.
- If the file cannot be opened or written, the program warns and goes on without it.
