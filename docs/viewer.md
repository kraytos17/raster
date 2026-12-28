# The window

How the windowed viewer works: what it opens, the mouse and keyboard controls, the
overlay, how it trades quality for frame rate, and what it saves. The terminal mode is
described in [terminal.md](terminal.md), all options in
[command-line.md](command-line.md).

- [Starting](#starting)
- [Models in the list](#models-in-the-list)
- [Drag and drop](#drag-and-drop)
- [Mouse](#mouse)
- [Keyboard](#keyboard)
- [Free camera](#free-camera)
- [List](#list)
- [Animation](#animation)
- [Turntable](#turntable)
- [Panoramas, materials and light](#panoramas-materials-and-light)
- [Overlay](#overlay)
- [Quality and pacing](#quality-and-pacing)
- [Saved settings](#saved-settings)
- [Screenshots](#screenshots)
- [Hidden windows and heat](#hidden-windows-and-heat)

## Starting

```sh
just run                                 # build, fetch the core sample models, open
just run-gltf path/to/model.glb          # start on a particular model
./bin/raster --size 1920x1080            # a particular window size
```

Run from the repository root: the model, panorama and material directories and
`screenshots/` are relative to the current directory. The window is 1280×720 unless a
size is saved or given, can be resized down to 480×360, and renders at the display's
pixel density.

If the model named with `--gltf` does not load, the viewer exits with an error.
Without `--gltf`, a model that does not load is skipped for the next one in the list.

## Models in the list

The list holds every `.glb` in `assets/models` and every folder there that contains a
`.gltf` of its own name. It follows the order of the model catalogue (see
[assets.md](assets.md)), with the built-in test sphere last. A file given with `--gltf`
or dropped on the window is added to it. With no sample models, the window opens on the
test sphere.

Models load in the background. The current one stays on screen and usable until the
next is ready, then the new one fades in. Another model starts at its own view,
playing, at normal speed; a dropped picture is removed, while a panorama or material
stays.

## Drag and drop

| Dropped file | Effect |
|---|---|
| `.glb`, `.gltf` | Opens the model. A file that fails to load leaves the list again |
| `.hdr` | A panorama: it lights the model, which stands in it |
| `.png`, `.jpg`, `.jpeg`, `.webp`, `.tga` twice as wide as high | The same, as a panorama |
| Other `.png`, `.jpg`, `.jpeg`, `.webp`, `.tga` | A picture shown on the model |

Extensions are matched in any case. A picture larger than 4096 pixels on a side is
scaled down. `I` reads the last dropped picture the other way, as a panorama or as a
picture; it does not apply to `.hdr` files. `Backspace` removes the picture, panorama
and material.

## Mouse

| Input | Effect |
|---|---|
| Left drag | Orbit, all the way round, over the top and underneath |
| Right or middle drag | Pan |
| Wheel | Zoom |
| Double-click on the model | Turn around that point |
| Double-click beside the model, when turning around a point | Turn around the whole model again |

`R` also goes back to the whole model. The mouse also works the
[list](#list), the [animation bar](#animation) and, in the
[free camera](#free-camera), the view direction.

## Keyboard

| Key | Effect |
|---|---|
| `Enter` (also keypad) | Open the list of models |
| `←` `→` | Previous / next model |
| `↑` `↓` | Zoom (repeats while held) |
| `R` | Reset the view |
| `C` | Free camera on / off |
| `T` | Turntable on / off |
| `1` | Final render |
| `2` | Clay: lighting only |
| `3` | Albedo |
| `4` | Normals |
| `5` | Roughness (green) and metalness (blue) |
| `6` | Wireframe |
| `7` | Depth |
| `Space` | Pause / play the animation |
| `Tab` | Next animation clip |
| `Shift` `←` `→` | Step the animation by 1/30 s and pause |
| `Page Up` / `Page Down` | Animation faster / slower |
| `V` | Next material variant, then the default |
| `Y` | Next bundled material, then the model's own |
| `N` | Next bundled panorama, then studio lighting |
| `-` / `=` | Panorama exposure down / up |
| `I` | Read the last dropped picture as a panorama, or back |
| `Backspace` | Remove material, picture and panorama |
| `[` `]` | Turn the sun by 5°, and a panorama with it (repeats) |
| `,` `.` | Lower / raise the sun by 5° (repeats) |
| `K` | Soft / hard shadows |
| `E` | Environment lighting on / off |
| `B` | Backdrop: studio, sky, night |
| `G` | Floor on / off |
| `M` | Next [quality](#quality-and-pacing) setting |
| `A` | Anti-aliasing on / off |
| `X` | Supersampling of a resting view on / off |
| `O` | Ambient occlusion on / off |
| `L` | Bloom on / off |
| `P` | Save a screenshot |
| `U` | Overlay: full, frame rate only, hidden |
| `F`, `F11` | Fullscreen |
| `H`, `F1` | Help |
| `J` | Latest log messages |
| `Esc` | Close the list, help or the log, leave the free camera, then quit |

The number keys are those of the main row. What the debug views and the lighting keys
show is described in [rendering.md](rendering.md).

## Free camera

`C` leaves the orbit at its current position and flies, into and through the model.
The mouse is captured and looks around, short of straight up and down.

| Input | Effect |
|---|---|
| `W` `A` `S` `D` | Move, level with the ground: looking down does not sink |
| `Q` / `E` | Down / up |
| `Shift` | Four times as fast |
| Wheel | Change the speed, from 1/16 to 16 times |
| `R` | Back to the model's starting view |
| `C`, `Esc` | Return to the orbit |

Speed scales with the size of the model. While flying, `W` `A` `S` `D` `Q` `E` only
move, so `A` and `E` do not switch anti-aliasing or environment lighting, and `↑` `↓`
do nothing. Other keys work as usual; changing model returns to the orbit.

## List

`Enter` opens a list beside the view. It has three tabs: models (grouped by catalogue
section), panoramas (starting with "Studio") and materials (starting with "The
model's own").

| Input | Effect |
|---|---|
| Typing | Keep entries that have every word in their name, description or section |
| `Backspace` | Delete a letter |
| `↑` `↓`, `Page Up` / `Page Down`, `Home` / `End` | Move the selection |
| Pointer, wheel | Select, scroll |
| `Enter`, click | Show the selection and close the list |
| `Tab` or `→` / `←` | Next / previous tab |
| `Esc` | Close |

The list takes all keys while it is open. The view beside it can still be turned with
the mouse.

## Animation

A model with an animation shows a bar at the bottom right with the clip number and the
time. Drag on the bar, or just above it, to go to any moment; click higher on the card
to pause or play. `Page Up` and `Page Down` step through the speeds 0.1, 0.25, 0.5, 1,
2 and 4.

Pausing runs the animation down and playing picks it up over about a third of a second,
and a new speed is taken up smoothly. Stepping and dragging are exact.

The bar is shown with the full overlay, while the list and the log are closed and the
window is wide enough. The keys work regardless.

## Turntable

The model turns on its own five seconds after it was opened or the camera was last
moved by hand, easing up to speed while the sharpened picture fades away. Pressing `T`
to turn it on starts it at once. Changing light, material or quality leaves it
turning, and `Space` pauses only the model's animation.

It does not turn in the free camera, while a mouse button is held on the view, or for a
model whose catalogue view starts inside it.

## Panoramas, materials and light

`N` steps through the `.hdr` files in `assets/panoramas`, `Y` through the materials in
`assets/materials`; [assets.md](assets.md) says how to get and write them. A dropped
or chosen panorama switches the backdrop to sky. `B` can change the backdrop while the
panorama goes on lighting the model.

`-` and `=` scale the exposure by 0.8 and 1.25 per press, between 1/16 and 16.

The sun can be raised and lowered between 2° and 88°. With a panorama, `[` and `]`
turn the whole picture, but only its sun rises and sets; a panorama with no sun that
stands out can only be turned.

With the floor off (`G`), a panorama is shown as if far away, with no ground under the
model.

## Overlay

The overlay scales with the desktop's display scale and is redrawn ten times a second
and on changes. In full it shows:

- **Model** (top left): name, note, triangle and mesh counts, animation, position in
  the list.
- **State** (top right): view, render size, quality, samples, light, exposure, sun,
  backdrop, shadows, material, effects and thread count.
- **Frame rate** (bottom left): the current rate, the average, the rate of the slowest
  hundredth of frames, a graph of the last 240 moving frames with the target rate
  dashed, and the milliseconds taken by backdrop, shadows, surfaces, glass, finish and
  upload. A view that is not moving reads "at rest".
- **Key hints** (bottom right) and the animation bar.

A window smaller than about 960×600 (at display scale 1) shows less. `U` reduces the
overlay to the frame rate, then hides it. `H` lists every control. `J` shows the latest
log messages; new warnings and errors also appear briefly on screen. See
[command-line.md](command-line.md) for the log itself.

## Quality and pacing

`M` cycles these settings:

| Setting | Moving picture | Smallest size per side |
|---|---|---|
| sharp, 30 fps (default) | Size follows the cost to hold 30 fps | 70%, 50% if a scene would run below about 15 fps |
| smooth, 60 fps | Holds 60 fps | 35% |
| fastest, 120 fps | Holds 120 fps | 35% |
| fixed 50% | Fixed size, coarser shading | 50% |
| fixed 35% | Fixed size, coarser shading | 35% |
| always full | Full size, no pixels reused | 100% |

A fixed size also applies while the view rests. `--fixed-resolution` stops the first
three from lowering the size. The debug views 3 to 7 are not scaled down by the first
three, and are not sharpened.

Changing the setting goes on from the size in use and adjusts from there. A larger size
that proved too slow is left alone for a while, longer each time, so that the picture
does not go back and forth between two sizes.

**While the picture moves**, very dense meshes are replaced by simplified ones that
stray by at most half a pixel, and smooth surfaces are shaded at one pixel in four. When
only the camera moves, many solid surfaces keep their colours from the frame before,
except in "always full" (see [architecture.md](architecture.md)).

**Pacing.** Each moving picture stays on screen for the same whole number of display
refreshes. On a 90 Hz display, a 60 fps setting is therefore shown at 45 and a 120 fps
setting at 90, and the overlay says so. Where the display allows adaptive vertical
sync, a late picture is shown at once instead of waiting for the next refresh.

**At rest.** After 80 ms without movement or animation, the final and clay views are
sharpened: full-resolution frames of the full meshes, with every pixel shaded, are
offset within a pixel and averaged, one per frame, up to 16 per pixel. The average
fades in once it has four. With `X` off, a single full-resolution frame is used. A
click, key, wheel turn, drop or resize interrupts this at once, so the window stays
responsive.

A sharpened picture that goes out of date dissolves into the new one over 0.3 seconds,
unless the camera was moved by hand or the window resized. At rest, switching between
the frame-rate settings leaves the picture as it is.

A newly loaded model that is not animating appears already supersampled, four samples
per pixel, if supersampling is on, the quality is not a fixed size and the window has
at most 3840×2160 pixels. That large buffer is freed after use. An animated model is
first drawn unseen to find the render size it can keep up.

Simplified meshes are cached in `raster-odin/lod` in your cache directory (`~/.cache`
by default), at most 512 MB. It can be deleted at any time.

## Saved settings

On closing, the window writes its choices to `raster-odin/window.txt` in your
configuration directory (`~/.config` by default):

- quality, backdrop, overlay and flying speed
- floor, shadows, environment lighting, ambient occlusion, bloom, anti-aliasing,
  supersampling and turntable
- window size and whether it was maximized

The view (1 to 7), help, log and animation pause are not saved. The file is plain text,
one name and value per line; lines that cannot be read are ignored. Delete it to return
to the defaults.

`--size`, `--hard-shadows` and `--no-antialias` override the saved values for one run
without replacing them. A run with `--frames` above zero neither reads nor writes the
file.

## Screenshots

`P` saves the current view without the overlay to
`screenshots/<model>-<milliseconds>.png`, at the window's full pixel size whatever the
quality setting, with full meshes and shading. The final and clay views are
supersampled four times when the window has at most 3840×2160 pixels.

## Hidden windows and heat

A window that is minimized, hidden or fully covered draws nothing until it is back; it
looks for that and for events every 100 ms. Animations wait meanwhile. With `--frames`
it keeps drawing, so that the run ends.

Rendering on the CPU keeps every core busy while the picture moves, and a laptop can
slow itself down from the heat. On Linux, if that costs the window its target frame
rate, it logs a warning once per run, which `J` shows. Better cooling or a cheaper
quality setting (`M`) helps. See [performance.md](performance.md) and
[troubleshooting.md](troubleshooting.md).
