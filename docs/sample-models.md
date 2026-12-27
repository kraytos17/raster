# Sample models and panoramas

Third-party assets that exercise the loader and the renderer, and give the window
something to show. They are downloaded, not committed: every file is listed with
its SHA-256 and source in `scripts/assets-core.txt` and
`scripts/assets-showcase.txt`.

```sh
just fetch-models      # 8 core models, about 85 MB; `just run` does this too
just fetch-showcase    # the rest: 60 models, 11 panoramas and 12 materials, about 655 MB more
just check-assets      # whether all of it is there, undamaged, and loads
```

A file that already matches its checksum is kept, so an interrupted run resumes.
Nothing is redistributed by this repository. Keep the attribution below if you
redistribute a file or publish renders that require it.

In the window, `←` and `→` step through every `.glb` in `assets/models`, and
every folder there holding a `.gltf` of the same name. `N` steps through the
panoramas in `assets/panoramas`, and `Y` puts the materials of `assets/materials` on
the model. Your own files can be added to any of these folders, and models and
panoramas also dropped onto the window.

## Core models

Measured with `just gltf FILE` (diffuse shading, 640×480, framed on its bounds);
the checksums are of that diffuse frame, not of the window's image.

| Model | File | Size | SHA-256 (short) | Verts | Tris | Bench checksum | App `--gltf` | Notes |
|---|---|---|---|---|---|---|---|---|
| DamagedHelmet | `DamagedHelmet.glb` | 3,773,916 | `a1e3b04de97b` | 14,556 | 15,452 | `c566e6c7a273995a` | ✓ presented | Most detailed test: dark battle-worn helmet, base+MR+normal textures. Dark albedo — check terminal render isn't crushed to black. |
| BoomBox | `BoomBox.glb` | 10,945,640 | `84c32a396684` | 3,575 | 6,036 | `d4ad5ffa493e6376` | ✓ presented | Textured boombox (single material, base texture). Large download, small triangle count. |
| Duck | `Duck.glb` | 120,484 | `65bf938f54d6` | 2,399 | 4,212 | `7d9ce404c9bdbb71` | ✓ presented | Classic rubber duck; metallicFactor 0. Fastest load/render smoke test. |
| Lantern | `Lantern.glb` | 9,872,848 | `2d7ea69e1f4b` | 4,145 | 5,394 | `3ca87b9806d993ec` | ✓ presented | Lantern with emissive glass, which glows. Good HDR range check. |
| Avocado | `Avocado.glb` | 8,328,156 | `85ae91e60ed5` | 406 | 682 | `e10c089a09e7621b` | ✓ presented | Low-poly avocado; factors default (metallic/roughness 1.0 printed by bench). Framing regression case: whole fruit must sit inside the frame with margin (previously cropped). |
| BrainStem | `BrainStem.glb` | 3,194,848 | `ddda3a53b5c9` | 34,159 | 61,666 | `57d7fcb9dd239b5e` | ✓ presented (59 submeshes) | 59 primitives × 59 plain-factor materials, no textures. Skinned and animated; per-part colors distinct, parts shadow each other (one shadow map over all submeshes). |
| VertexColorTest | `VertexColorTest.glb` | 26,220 | `58006bdcff80` | 72 | 36 | `5da62b2aefbf7366` | ✓ presented | COLOR_0 fixture (Khronos sample): second mesh carries per-vertex colors multiplied into diffuse/PBR base color (checksum differs from pre-COLOR_0 baseline `dbc246227936ca32`). |

## Catalogue

The window shows the models in this order, your own files before the test charts,
and starts each from a view that suits it. Order, views and these tables come from
`assets/models/catalogue.txt`; after editing it, run `just catalogue`. All but the
core models are from the
[Khronos glTF Sample Assets](https://github.com/KhronosGroup/glTF-Sample-Assets), at a
pinned commit.

<!-- Made from assets/models/catalogue.txt by `just catalogue`. -->

### Core models

`just run` downloads these.

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| FlightHelmet | Leather, rubber, glass and metal on a stand | 94,722 | CC0, Gary Hsu |
| DamagedHelmet | Battle-worn helmet: dark metal, glass, emissive screens | 15,452 | CC BY 4.0, ctxwing; CC-BY-NC-4.0, theblueturtle_ |
| BoomBox | Glossy plastic and a glowing button | 6,036 | CC0, Microsoft |
| Duck | The classic; smallest and quickest to load | 4,212 | SCEA, Sony |
| Lantern | Wood, iron and glowing glass | 5,394 | CC0, sbtron; CC0, Frank Galligan |
| Avocado | Low polygons, high detail textures | 682 | CC0, Microsoft |
| BrainStem | Animated robot of 59 parts, without textures | 61,666 | LicenseRef-Poser-EULA, Keith Hunter |

### Scenes and heavy geometry

Fly into these with `C`.

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| Sponza | Atrium interior, 25 materials; zoom out for the outside | 262,267 | LicenseRef-CRYENGINE-Agreement, Crytek |
| ABeautifulGame | Chess set, the heaviest model here | 1,499,072 | CC BY 4.0, MaterialX Project; CC BY 4.0, Ed Mackey |
| CarConcept | Concept car: paint, glass, interior | 213,347 | CC BY 4.0, Eric Chadwick |
| CommercialRefrigerator | Glass door over rows of bottles | 208,679 | CC BY 4.0, Eric Chadwick; CC BY 4.0, Sean Thomas |
| ChronographWatch | Fine dial and strap detail | 100,002 | CC BY 4.0, Eric Chadwick |
| AntiqueCamera | Camera on a tripod | 20,066 | CC0, Maximillan Kamps |
| SciFiHelmet | Dense normal and occlusion maps | 23,358 | CC0, Michael Pavlovic; CC0, Norbert Nopper |
| TrafficCone | Two cones on asphalt | 17,224 | CC BY 4.0, hinndia; CC0, Rob Tuytel |
| ToyCar | Clearcoat, sheen cloth and glass together | 108,936 | CC0, Guido Odendahl; CC0, Eric Chadwick |

### Cloth and sheen

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| GlamVelvetSofa | Velvet; `V` switches fabric colours | 4,196 | CC BY 4.0, Eric Chadwick |
| SheenWoodLeatherSofa | Leather, wood and fabric cushions | 46,492 | CC BY 4.0, Eric Chadwick; CC0, Fran Calvente |
| SheenChair | Fabric chair with variants | 39,936 | CC0, Eric Chadwick |
| ChairDamaskPurplegold | Patterned damask | 9,984 | CC BY 4.0, Eric Chadwick |
| SpecularSilkPouf | Silk with a specular tint | 81,280 | CC BY 4.0, Eric Chadwick |
| Corset | Stitched fabric and leather | 18,324 | CC0, Microsoft |
| MaterialsVariantsShoe | `V` cycles three colourways | 22,700 | CC BY 4.0, Shopify |

### Coatings, iridescence and brushed metal

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| ClearcoatWicker | Lacquer over woven wicker | 3,072 | CC0, Eric Chadwick |
| CarbonFibre | Anisotropic weave under clearcoat | 3,968 | CC BY 4.0, Eric Chadwick |
| AnisotropyBarnLamp | Brushed copper lamp | 10,203 | CC BY 4.0, Eric Chadwick |
| PotOfCoals | Emissive coals and a coated pot | 18,223 | CC BY 4.0, Eric Chadwick |
| IridescenceAbalone | Iridescent shell | 6,036 | CC BY 4.0, Abby Crawford; CC BY 4.0, Eric Chadwick |
| IridescentDishWithOlives | Iridescent glass dish | 24,448 | CC BY 4.0, Eric Chadwick |
| IridescenceLamp | Lamp with an iridescent glass base | 18,866 | CC BY 4.0, Eric Chadwick |

### Glass and transmission

Refraction and absorption follow each material's thickness.

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| DragonAttenuation | Amber dragon: absorption by thickness over a checked cloth; `V` switches to a surface tint | 134,995 | CC0, Adobe; Stanford scan terms, Morgan McGuire's Computer Graphics Archive; Stanford scan terms, Stanford University Computer Graphics Laboratory |
| MosquitoInAmber | Cloudy amber with an insect inside | 14,349 | CC BY 4.0, Loic Norgeot; CC BY 4.0, Sketchfab |
| GlassVaseFlowers | Flowers seen through glass vases | 14,036 | CC0, Eric Chadwick; CC0, Rico Cilliers |
| GlassHurricaneCandleHolder | Glass holder with a printed label | 4,126 | CC BY 4.0, Eric Chadwick |
| GlassBrokenWindow | Shattered pane | 987 | CC BY 4.0, Eric Chadwick |
| LightsPunctualLamp | Lamp lit by its own lights | 6,000 | CC BY 4.0, DGG |
| StainedGlassLamp | Stained glass, in KTX2 textures | 35,132 | CC BY 4.0, Eric Chadwick |
| SunglassesKhronos | Tinted lenses | 13,396 | CC BY 4.0, Eric Chadwick |
| WaterBottle | Metal and plastic bottle | 4,510 | CC0, Microsoft |

### Animation and morph targets

`Tab` changes clip, `Space` pauses.

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| Fox | Skinned fox with three clips | 576 | CC0, PixelMannen; CC BY 4.0, tomkranis; CC BY 4.0, @AsoboStudio and @scurest |
| CesiumMan | Skinned walking figure | 4,672 | CC BY 4.0, Cesium |
| CesiumMilkTruck | Turning wheels | 3,624 | CC BY 4.0, Cesium |
| MorphStressTest | Many morph targets | 2,412 | CC BY 4.0, Ed Mackey |

### Objects

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| BarramundiFish | Scanned fish | 3,864 | CC0, Microsoft |
| USDShaderBallForGltf | Material preview ball | 32,996 | CC BY 4.0, Geometry and textures: Chris Rydalch; original specification and validation: André Mazzone; original scene, inspiration and consultation: Thomas Anagnostou; glTF conversion: Eric Chadwick |

### Feature test charts

Each shows one feature as a grid that should read correctly.

| Model | What to look at | Triangles | Licence |
|---|---|---|---|
| MetalRoughSpheres | Metalness against roughness | 501,776 | CC BY 4.0, Ed Mackey |
| ClearCoatTest | Clearcoat | 37,116 | CC BY 4.0, Ed Mackey |
| TransmissionTest | Transmission | 128,775 | CC0, Adobe |
| SheenTestGrid | Sheen colour and roughness | 21,646 | CC0, Eric Chadwick |
| IORTestGrid | Index of refraction | 30,945 | CC0, Eric Chadwick |
| EmissiveStrengthTest | HDR emission; try bloom with `L` | 90 | CC BY 4.0, Ed Mackey |
| NormalTangentTest | Normal maps and tangents | 7,774 | CC0, Ed Mackey |
| TextureTransformMultiTest | UV offset, rotation and scale | 3,956 | CC BY 4.0, Ed Mackey |
| AlphaBlendModeTest | Opaque, mask and blend | 61 | CC BY 4.0, Ed Mackey |
| UnlitTest | Unlit materials | 88 | CC BY 4.0, Ed Mackey |
| VertexColorTest | Colours per vertex | 36 | CC BY 4.0, Ed Mackey |
| AnisotropyRotationTest | Direction of brushed highlights | 13,876 | CC BY 4.0, Ed Mackey |
| AttenuationTest | Colour absorbed over thickness, at several scales | 292 | CC BY 4.0, Ed Mackey |
| TextureSettingsTest | Repeated, mirrored and clamped textures; one and two sides | 72 | CC BY 4.0, Ed Mackey |
| NegativeScaleTest | Mirrored nodes | 7,724 | CC BY 4.0, Ed Mackey |
| PrimitiveModeNormalsTest | Points, lines and triangles, with and without normals | 1,051,130 | CC0 |
| MeshPrimitiveModes | Points, lines, strips, loops and fans | 42 | CC0, Marco Hutter |
| SimpleSparseAccessor | Vertices moved by sparse data | 12 | CC BY 4.0, Marco Hutter |
| InterpolationTest | Step, linear and cubic animation | 110 | CC0, Khronos |
| AnimatedMorphCube | Morph targets in quantized data | 12 | CC0, Microsoft |
| MorphPrimitivesTest | Morph target over two parts, compressed with Draco | 32 | CC BY 4.0, ft-lab; CC BY 4.0, Frank Galligan |
| RecursiveSkeletons | Skins that share meshes and joints | 6,384 | CC BY 4.0, Cesium |
| BrainStemMeshopt | BrainStem compressed with meshopt | 61,666 | LicenseRef-Poser-EULA, Keith Hunter |

<!-- End of the catalogue. -->

Some models also carry trademarks (Khronos, Cesium, DGG, UX3D logos) that their
licences do not cover.

## Panoramas

4K HDR panoramas from [Poly Haven](https://polyhaven.com), all CC0. Each lights
the model, which stands in it; `-` and `=` set the exposure.

| Panorama | Light |
|---|---|
| `noon_grass` | Lawn under a high sun |
| `brown_photostudio_02` | Loft with soft window light |
| `forest_slope` | Dappled green woodland |
| `venice_sunset` | Low warm sun over water |
| `spruit_sunrise` | Grassland at sunrise |
| `cannon` | Overcast hilltop |
| `kloofendal_48d_partly_cloudy_puresky` | Blue sky with scattered clouds |
| `studio_small_09` | White photo studio |
| `royal_esplanade` | Bright interior hall |
| `shanghai_bund` | City lights at dusk |
| `dikhololo_night` | Night in the bush, lights on the horizon |

`assets/panoramas.txt` sets their order, exposure, and how high above the floor each
counts as taken from. `kloofendal_48d_partly_cloudy_puresky` shows only a sky, so the
model stands on a plain ground lit by it.

## Materials

`Y` in the window steps through these, on any model. The descriptions are in
`assets/materials`. The 1K textures are from [Poly Haven](https://polyhaven.com), all
CC0, and are downloaded to `assets/textures/library`.

| Material | Textures |
|---|---|
| `bark` | `bark_brown_02` |
| `brick` | `red_brick` |
| `car_paint` | none: plain values |
| `chrome` | none: plain values |
| `concrete` | `concrete_floor_worn_001` |
| `copper` | none: plain values |
| `denim` | `denmin_fabric_02` |
| `gold` | none: plain values |
| `gravel` | `gravel_stones` |
| `leather` | `brown_leather` |
| `marble` | `marble_01` |
| `metal_plate` | `metal_plate` |
| `plaster` | `white_plaster_02` |
| `rust` | `rusty_metal_02` |
| `tiles` | `floor_tiles_06` |
| `wood` | `wood_floor` |

## Loader support

The formats and extensions that load are listed under
[glTF support](../README.md#gltf-support). A file that *requires* anything else
fails with `UnsupportedGltf` before anything is drawn.

## Run them

```sh
just build && just bench

# Window: every model in assets/models (H lists the controls)
just run

# The window, starting on one model
just run-gltf assets/models/DamagedHelmet.glb
./bin/raster --gltf assets/models/BoomBox.glb

# Terminal presenter (interactive; WASD/arrows, E/Q, ESC/Ctrl-C quits)
just run-terminal-gltf assets/models/Duck.glb

# Terminal still frame to a file (deterministic; byte-compare across runs)
./bin/raster --terminal --gltf assets/models/DamagedHelmet.glb --frames 1 > /tmp/helmet.ansi

# Bench diagnostic (stats + diffuse checksum, fast)
just gltf assets/models/Lantern.glb
```

Captured terminal frames can be decoded back to PNG for inspection
(80×24 fallback grid when stdout is piped; quadrant, half-block and
braille glyphs, cursor moves, and clears are understood):

```sh
just tools ansi-to-png /tmp/helmet.ansi /tmp/helmet.png 4
```

## Manual testing checklist (interactive)

Prereqs: `just build && just bench` (or any `just run*` recipe, which
builds made-to-order). Controls — window: drag to orbit, wheel to
zoom, `C` for the free camera, `H` for the rest. Terminal: WASD/arrows + E/Q,
**mouse wheel dollies forward/back**, ESC or Ctrl-C quits and must restore the cursor and shell echo (type something afterwards; the
presenter uses the alternate screen, so your shell content reappears
underneath on exit — if the shell is left raw/hidden-cursor after a
hard kill, run `reset`).

Per model — window first, then terminal spot-check:

- **DamagedHelmet** (`just run-gltf assets/models/DamagedHelmet.glb`):
  dark shell with a bright specular streak on the visor, chin-guard
  highlights, scratch/normal detail visible when zoomed (wheel in). Terminal: centred
  silhouette, highlights not crushed to pure black.
- **BoomBox** (`just run-gltf assets/models/BoomBox.glb`): black and
  silver body, cyan PLAY button, speaker grille, handle on top. Zoom
  in — grille texture should resolve instead of smearing into
  blocks.
- **Duck** (`just run-terminal-gltf assets/models/Duck.glb`): yellow
  body, orange beak, black eye dot. Fastest sanity check; use it first
  after any presenter change.
- **Lantern** (`just run-gltf assets/models/Lantern.glb`): wooden post,
  metal frame, and lantern glass that glows (emissive).
- **Avocado** (`just run-gltf assets/models/Avocado.glb`): whole fruit
  inside the frame with margin (framing regression case), green skin
  gradient, brown pit. If the pit fills the screen, the framing fix
  has regressed.
- **BrainStem** (`./bin/raster --gltf assets/models/BrainStem.glb`):
  animated humanoid robot with distinct per-part colors (teal/gold/grey).
  It has one animation clip.
- **VertexColorTest** (`just run-gltf assets/models/VertexColorTest.glb`):
  red, green and blue check marks in two rows above a "Sample pass"
  label.

Glyph modes: `--glyphs quad` (default), `--glyphs braille` or
`--glyphs half`
(`./bin/raster --terminal --glyphs half`, `just run-terminal --glyphs half`).
Press **`g`** while running to cycle quad → braille → half — useful for
A/B-ing terminals whose font rendering of block glyphs leaves thin
seams or slivers (half mode only uses space and ▀, which every terminal
aligns exactly).

Terminal notes for the `unicode` protocol (kitty, iTerm2 and Sixel send images
instead): output uses 2×2 quadrant-block glyphs
(▘▝▀▖▌▞▛ plus space) with the best two-color split per cell, i.e. twice
the horizontal detail of plain half-blocks; the render resolution tracks
the terminal size and its measured cell aspect (from the window's pixel
size), so the image fills the window without stretching and re-frames
itself on resize until you move the camera. Scrolling in the alternate
screen must never quit: wheel input arrives as SGR mouse events or
arrow keys (`ESC [ A` / `ESC O A`) and all are handled; only a lone
ESC, Ctrl-C quits. Automated regression: `just terminal-check` (pty
wheel/arrow storm, split sequences, resize, idle or running animation,
ESC quit) or `just terminal-check assets/models/DamagedHelmet.glb`.

Terminal resize exercise (any model, interactive terminal):

1. Launch `just run-terminal-gltf assets/models/DamagedHelmet.glb`.
2. Drag the window narrower, then wider, then shorter: the image must
   refit preserving aspect (letterbox bars, no stretching), recenter,
   and leave no stale glyphs from the previous size.
3. Shrink to a tiny size (e.g. 24×8): still a coarse-but-coherent
   image; grow back — full redraw, movement still responsive.
4. Stop moving for a few seconds: output should go quiet (idle frames
   are skipped, not re-emitted), then resume instantly on the next key.

Headless equivalents (no interactive terminal needed):

```sh
./bin/raster --terminal --gltf assets/models/Duck.glb --frames 1 > /tmp/a.out 2>/tmp/a.err
./bin/raster --terminal --gltf assets/models/Duck.glb --frames 1 > /tmp/b.out 2>/dev/null
cmp /tmp/a.out /tmp/b.out && echo deterministic
SDL_VIDEO_DRIVER=dummy ./bin/raster --gltf assets/models/DamagedHelmet.glb --frames 2
```
