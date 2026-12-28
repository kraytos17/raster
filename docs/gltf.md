# glTF support

Which glTF 2.0 files load, what is read from them and what is rejected. How materials and
lights look is in [rendering.md](rendering.md).

Loading is all or nothing: a malformed or unsupported file gives a typed error and no
partial model. Some things that do not affect correctness are ignored with a message in
the [log](command-line.md) instead, see [Known limits](#known-limits).

- [Containers and data](#containers-and-data)
- [Images and samplers](#images-and-samplers)
- [Scene](#scene)
- [Geometry](#geometry)
- [Materials and variants](#materials-and-variants)
- [Animation](#animation)
- [Extensions](#extensions)
- [Errors](#errors)
- [Known limits](#known-limits)

## Containers and data

- `.gltf` and binary `.glb` (version 2). Buffers may be the GLB binary chunk, `data:` URIs
  or files next to the model.
- File URIs must be relative. Absolute paths and URIs with a scheme such as `https://` are
  rejected.
- Sparse accessors, interleaved views and quantized attributes
  (`KHR_mesh_quantization`).
- `EXT_meshopt_compression`, with a built-in decoder: all three modes and the octahedral,
  quaternion and exponential filters.
- `KHR_draco_mesh_compression`, for triangle lists only, decoded by libdraco.

## Images and samplers

PNG, JPEG, WebP (`EXT_texture_webp`) and KTX2 (`KHR_texture_basisu`) images, from files,
`data:` URIs or buffer views. PNG, WebP and KTX2 images may be at most 16384 pixels a side
and 64 million pixels. Only the finest level of a KTX2 file is read; mip levels are
rebuilt. Textures are decoded on several threads.

Wrap modes and magnification and minification filters follow the sampler, with repeat and
trilinear filtering as defaults. A sampler may also carry an `anisotropy` number (1 to
16, default 1), which is not part of glTF 2.0; it applies with linear magnification and
trilinear minification.

Base colour, emissive, sheen colour and specular colour textures are read as sRGB; all
others, including the roughness and strength values that may share an image with a
colour, are read as they are.

## Scene

- One scene is shown: the file's `scene`, or the first.
- Node hierarchies, with a matrix or translation, rotation and scale, up to 128 levels
  deep. A transform that mirrors keeps faces the right way out.
- Punctual lights (`KHR_lights_punctual`).
- The first perspective camera of the scene sets the starting view in the terminal. The
  window frames the model itself. An orthographic camera is ignored with a warning.

## Geometry

- All seven primitive modes: triangles, strips, fans, points, lines, line strips and line
  loops. Points and lines without normals are drawn unlit.
- Positions, normals, tangents, two UV sets, vertex colours (RGB or RGBA), joints and
  weights.
- Missing normals are computed from the triangles. If any primitive lacks tangents,
  tangents are computed for the whole file.

**Double-sided** materials show their back faces. In addition, when every triangle of a
model faces within a quarter turn of one common direction, as in a sheet or a relief, the
viewer draws the back faces of all its materials and variants, whatever the file says.
Otherwise such a model would vanish when seen from behind.

## Materials and variants

Core metallic-roughness with normal, occlusion, emissive and base colour textures, the
`OPAQUE`, `MASK` and `BLEND` alpha modes, and the material extensions listed below.
Factors outside their range are clamped; `specularColorFactor` may exceed 1, and the
reflectance it gives stops at 1. An occlusion map that is the same image and
sampler as the metallic-roughness map is loaded once.

`KHR_materials_variants` sets can be switched in the window, or chosen by name or index
with `--variant` (see [command-line.md](command-line.md)). An unknown variant fails the
load.

## Animation

- Skeletal skinning, morph targets (positions, normals, tangents, UVs and vertex colours)
  and node transforms.
- `STEP`, `LINEAR` and `CUBICSPLINE` interpolation.
- Several clips, each looping over its own duration.

Skinning uses four joints per vertex, with the weights normalized.

## Extensions

A file may list only these in `extensionsRequired`. Anything else fails the load with
`UnsupportedGltf`.

| Kind | Extensions |
|---|---|
| Materials | `KHR_materials_anisotropy`, `KHR_materials_clearcoat`, `KHR_materials_emissive_strength`, `KHR_materials_ior`, `KHR_materials_iridescence`, `KHR_materials_retroreflection`, `KHR_materials_sheen`, `KHR_materials_specular`, `KHR_materials_transmission`, `KHR_materials_unlit`, `KHR_materials_variants`, `KHR_materials_volume` |
| Textures | `EXT_texture_webp`, `KHR_texture_basisu`, `KHR_texture_transform` |
| Geometry | `EXT_meshopt_compression`, `KHR_draco_mesh_compression`, `KHR_mesh_quantization` |
| Lights | `KHR_lights_punctual` |
| Metadata, ignored | `KHR_xmp`, `KHR_xmp_json_ld` |

An extension that is only listed in `extensionsUsed` and is not supported gives a warning:
the model loads but may look different.

## Errors

The reason behind an error is logged at `debug` level, naming the accessor, node or
material concerned; see [command-line.md](command-line.md) for the log.

| Error | Typical cause |
|---|---|
| `FileNotFound` | The model, a buffer or an image cannot be read |
| `MalformedGltf` | Broken container or JSON, an index or range outside its data, a wrong type or count, compressed data that does not decode |
| `UnsupportedGltf` | A required extension outside the list; an absolute or remote URI; an image that is not PNG, JPEG, WebP or KTX2, or is too large |
| `MalformedImage` | An image that cannot be decoded |
| `EmptyMesh` | The scene has nothing to draw |
| `AllocationFailed` | Not enough memory |

`UnsupportedGltf` also covers:

- a primitive mode outside 0 to 6, or a Draco primitive that is not a triangle list;
- a node scaled to zero that no animation moves, unless it is skinned;
- matrix accessors anywhere but inverse bind matrices;
- integer attributes that are neither normalized nor allowed by quantization;
- index accessors that are not unsigned 8, 16 or 32 bit scalars;
- accessors without a buffer view above 16 million elements, and meshopt views above
  512 MiB decoded.

## Known limits

| Limit | Behaviour |
|---|---|
| `normalTexture.scale` | Ignored; normal maps apply at full strength |
| `JOINTS_1`, `TEXCOORD_2` and higher | Ignored |
| Orthographic cameras | Ignored |
| More than one directional or eight further lights | See [lighting](rendering.md#sun-and-punctual-lights) |
| Morph `COLOR_0` on a primitive without vertex colours | Ignored |
| Animation weights that do not match the number of morph targets | That channel is not played |
