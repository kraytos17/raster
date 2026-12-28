# Sample models and panoramas

This page lists the third-party models, panoramas and materials that exercise the loader
and the renderer, and what to look for in them. [Assets](assets.md) covers downloading,
checking and adding files.

```sh
just fetch-models      # 8 core models, about 85 MB; `just run` does this too
just fetch-showcase    # the rest: 60 models, 11 panoramas and textures for 12 materials, about 655 MB more
```

Nothing is redistributed by this repository. Keep the attribution below if you
redistribute a file or publish renders that require it.

In the window, `←` and `→` step through the models, `N` through the panoramas and `Y`
through the materials; [the viewer](viewer.md) has the other controls.

## Core model measurements

Measured with `just gltf FILE` (diffuse shading, 640×480, framed on its bounds).
The checksums are of that diffuse frame, not of the window's image. The core download
also holds FlightHelmet, which is not in this table.

| Model | File | Size | SHA-256 (short) | Verts | Tris | Bench checksum | App `--gltf` | Notes |
|---|---|---|---|---|---|---|---|---|
| DamagedHelmet | `DamagedHelmet.glb` | 3,773,916 | `a1e3b04de97b` | 14,556 | 15,452 | `c566e6c7a273995a` | ✓ presented | Most detailed test: dark battle-worn helmet, base+MR+normal textures. Dark albedo — check terminal render isn't crushed to black. |
| BoomBox | `BoomBox.glb` | 10,945,640 | `84c32a396684` | 3,575 | 6,036 | `d4ad5ffa493e6376` | ✓ presented | Textured boombox (single material, base texture). Large download, small triangle count. |
| Duck | `Duck.glb` | 120,484 | `65bf938f54d6` | 2,399 | 4,212 | `7d9ce404c9bdbb71` | ✓ presented | Classic rubber duck; metallicFactor 0. Fastest load/render smoke test. |
| Lantern | `Lantern.glb` | 9,872,848 | `2d7ea69e1f4b` | 4,145 | 5,394 | `3ca87b9806d993ec` | ✓ presented | Lantern with emissive glass, which glows. Good HDR range check. |
| Avocado | `Avocado.glb` | 8,328,156 | `85ae91e60ed5` | 406 | 682 | `e10c089a09e7621b` | ✓ presented | Low-poly avocado; factors default (metallic/roughness 1.0 printed by bench). Framing regression case: the whole fruit must sit inside the frame with margin. |
| BrainStem | `BrainStem.glb` | 3,194,848 | `ddda3a53b5c9` | 34,159 | 61,666 | `57d7fcb9dd239b5e` | ✓ presented (59 submeshes) | 59 primitives × 59 plain-factor materials, no textures. Skinned and animated; per-part colors distinct, parts shadow each other (one shadow map over all submeshes). |
| VertexColorTest | `VertexColorTest.glb` | 26,220 | `58006bdcff80` | 72 | 36 | `5da62b2aefbf7366` | ✓ presented | COLOR_0 fixture (Khronos sample): second mesh carries per-vertex colors multiplied into diffuse/PBR base color. |

## Catalogue

The window shows the models in this order, your own files before the test charts,
and starts each from a view that suits it. Order, views and these tables come from
[`assets/models/catalogue.txt`](assets.md#the-model-catalogue). FlightHelmet and the
models outside the core set come from the
[Khronos glTF Sample Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) at a
pinned commit; the other core models come from the older
[glTF Sample Models](https://github.com/KhronosGroup/glTF-Sample-Models) repository.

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

[`assets/panoramas.txt`](assets.md#the-panorama-list) sets their order and how each is
shown. `kloofendal_48d_partly_cloudy_puresky` shows only a sky, so the model stands on a
plain ground lit by it.

## Materials

`Y` in the window steps through these, on any model. They are described by
[`.rmat` files](assets.md#rmat-materials) in `assets/materials`. The 1K textures are from
[Poly Haven](https://polyhaven.com), all CC0, and are downloaded to
`assets/textures/library`.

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

## Checking the renderer by eye

Open one model with `just run-gltf assets/models/NAME.glb`. Drag to orbit, wheel to zoom.

| Model | What a correct picture shows |
|---|---|
| DamagedHelmet | Dark shell with a bright specular streak on the visor and highlights on the chin guard; scratch and normal detail when zoomed in |
| BoomBox | Black and silver body, cyan PLAY button, speaker grille and handle; zoomed in, the grille resolves instead of smearing into blocks |
| Duck | Yellow body, orange beak, black eye dot; the quickest sanity check |
| Lantern | Wooden post, metal frame and glowing glass |
| Avocado | The whole fruit inside the frame with margin, a green gradient on the skin and a brown pit; a pit filling the screen means the framing is wrong |
| BrainStem | Animated robot with distinct teal, gold and grey parts |
| VertexColorTest | Red, green and blue check marks in two rows above a "Sample pass" label |

The models load only if their [glTF features](gltf.md) are supported. Checks in a
terminal, including the resize exercise, are in [terminal mode](terminal.md).
