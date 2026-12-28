# raster

A real-time 3D renderer that runs entirely on the CPU, written in Odin.

It loads glTF models with physically based materials, animation and shadows, and draws
them into an SDL3 window or a plain terminal. There is no GPU, graphics API or
third-party rendering code: transforms, clipping, rasterization, texture filtering,
lighting, tone mapping and anti-aliasing are implemented here, with SIMD and a tiled,
multi-threaded pipeline. SDL puts the finished pixels on the screen, and SDL_ttf draws
the window's overlay text.

[![CI](https://github.com/kraytos17/raster/actions/workflows/ci.yml/badge.svg)](https://github.com/kraytos17/raster/actions/workflows/ci.yml)

## Features

- **Materials:** glTF metallic-roughness with clearcoat, sheen, specular, IOR,
  retroreflection, anisotropy, iridescence, transmission, volume and unlit.
- **Lighting:** a sun with soft shadows, punctual lights, image-based lighting, and
  360-degree panoramas that light a model and give it a ground to stand on.
- **Animation:** skinning, morph targets and node animation.
- **Image quality:** anisotropic filtering, linear-light HDR, ACES tone mapping,
  anti-aliasing, and a resting view that sharpens to 16 samples per pixel.
- **Speed:** tile-based multi-threading, deferred 8-wide SIMD shading, adaptive render
  resolution, simplified meshes and reused pixels while the camera moves.
- **Terminals:** kitty graphics, iTerm2 images, Sixel, or true-colour characters that
  work anywhere.

## Quick start

You need an x86-64 CPU with AVX2, Linux, the Odin compiler and a few libraries. On Arch
Linux:

```sh
sudo pacman -S --needed clang lld just sdl3 sdl3_ttf libwebp draco basis-universal git curl
```

```sh
git clone git@github.com:kraytos17/raster.git
cd raster
just doctor     # check the toolchain and the shared libraries
just run        # build, fetch the core sample models (about 85 MB), open the window
```

`just fetch-showcase` adds the rest of the sample models, lighting panoramas and
materials (about 655 MB). Run everything from the repository root, as asset paths are
relative to it. Other distributions and building without `just` are covered in
[docs/building.md](docs/building.md).

Other ways in:

```sh
just run-gltf path/to/model.glb                   # your own model in the window
just run-terminal                                 # the built-in scene in your terminal
just run-terminal-gltf assets/models/Duck.glb     # a model in your terminal
```

## Using the window

| Input | Effect |
|---|---|
| Left drag / right drag / wheel | Orbit / pan / zoom |
| Double-click | Turn around that point |
| `←` `→`, `Enter` | Previous or next model; list of models, panoramas and materials |
| `C` | Free camera: mouse to look, `W` `A` `S` `D` `Q` `E` to move |
| `1` to `7` | Final render, clay, albedo, normals, roughness and metalness, wireframe, depth |
| `M` | Quality: how sharp against how fast |
| `N`, `Y` | Next panorama, next material |
| `P` | Save a screenshot |
| `H` | All keys |
| `Esc` | Close a panel, leave the free camera, quit |

You can also drop a model, picture or panorama onto the window. Everything else is in
[docs/viewer.md](docs/viewer.md).

## Using the terminal

```sh
./bin/raster --terminal --gltf model.glb --glyphs braille
```

`W` `A` `S` `D` and the arrows move, `E` and `Q` go up and down, `G` changes the
characters and `Esc` quits. Protocols and glyph modes are described in
[docs/terminal.md](docs/terminal.md).

## Documentation

| Page | Contents |
|---|---|
| [Window](docs/viewer.md) | All controls, the overlay, quality settings, saved preferences |
| [Terminal](docs/terminal.md) | Display protocols, glyph modes, input, capturing output |
| [Command line](docs/command-line.md) | Options, environment variables, the log |
| [Rendering](docs/rendering.md) | Materials, lighting, shadows, transparency, image quality |
| [glTF support](docs/gltf.md) | Formats, extensions and what is rejected |
| [Architecture](docs/architecture.md) | How a frame is drawn, source layout, engineering rules |
| [Performance](docs/performance.md) | What costs time and memory, benchmarks, profiling |
| [Performance history](docs/perf-history.md) | Every optimisation tried, with measurements and checksums |
| [Building](docs/building.md) | Requirements and build variants |
| [Development](docs/development.md) | Recipes, tests, CI and tools |
| [Assets](docs/assets.md) | Downloads, materials and the asset file formats |
| [Sample models](docs/sample-models.md) | What each model shows, and licences |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and fixes |

## Development

```sh
just check      # type-check and vet every package
just test       # run all tests
just verify     # both, and all builds
```

The same input gives the same pixels for any number of threads, and changes meant only to
make things faster leave the pinned checksums identical. See
[docs/development.md](docs/development.md) before changing the code.

## Limitations

- Linux is the only supported platform.
- It is a viewer and renderer, not an engine: no scene editor, physics or asset pipeline.
- Shadows come from the sun only, and blended triangles are sorted per triangle.
- Large windows cost speed: cost is mostly per pixel, so a heavy scene is drawn at a
  lower resolution while it moves.

## License

[MIT](LICENSE).

meshoptimizer, in `native/meshoptimizer`, is under the MIT license of its author.
JetBrains Mono is distributed under the SIL Open Font License
([`assets/fonts/OFL.txt`](assets/fonts/OFL.txt)). Downloaded sample models carry their
own licenses from the Khronos glTF Sample Models repository; they are not part of this
repository.
