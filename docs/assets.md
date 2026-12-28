# Assets

This page covers the `assets/` directory: what is committed, how the sample files are
downloaded and checked, how to add your own, and the text formats that describe
materials, panoramas and models. What the samples show is in
[sample models](sample-models.md).

## Contents

- [Layout](#layout)
- [Downloading](#downloading)
- [Checking](#checking)
- [Your own files](#your-own-files)
- [.rmat materials](#rmat-materials)
- [The panorama list](#the-panorama-list)
- [The model catalogue](#the-model-catalogue)
- [Licences](#licences)

## Layout

All paths are relative to the working directory, so run the program from the repository
root.

| Path | Contents | Committed |
|---|---|---|
| `assets/textures/studio*` | Default lighting: irradiance and prefiltered levels as `.hdr`, and `studio.ibl` | Yes |
| `assets/textures/pbr_env*` | Light of an open sky; also used by tests and benchmarks | Yes |
| `assets/textures/pbr_*.tga`, `checker.png` | Maps of the built-in scene and test material | Yes |
| `assets/textures/library/` | 1K textures of the bundled materials | Downloaded |
| `assets/materials/*.rmat` | Materials; `pbr_demo.rmat` is for tests and benchmarks | Yes |
| `assets/models/catalogue.txt` | Order, sections, first views and notes of the models | Yes |
| `assets/models/*.obj`, `triangle.gltf`, `triangle.bin` | Small test geometry | Yes |
| `assets/models/*.glb`, `assets/models/*/` | Sample models | Downloaded |
| `assets/panoramas.txt` | Order, exposure and height of the panoramas | Yes |
| `assets/panoramas/` | HDR panoramas | Downloaded |
| `assets/fonts/` | JetBrains Mono, built into the program | Yes |

## Downloading

```sh
just fetch-models      # the 8 core models, about 85 MB
just fetch-showcase    # also 60 more models, 11 panoramas and 12 material texture sets, about 655 MB
```

`just run` fetches the core models first, and carries on with what is there if that fails.

The manifests are `scripts/assets-core.txt` and `scripts/assets-showcase.txt`, one file
per line: SHA-256, path under `assets/`, URL. Lines starting with `#` are comments.
`scripts/fetch-assets.sh MANIFEST...` downloads them with `curl`, four at a time:

- A file that already matches its checksum is kept, so running again resumes.
- A download goes to a temporary file and takes its name only if the checksum matches.
- A mismatch or a failed download makes the script fail; run it again.

Without `just`:

```sh
sh scripts/fetch-assets.sh scripts/assets-core.txt scripts/assets-showcase.txt
```

## Checking

`just check-assets` checks everything in both manifests, so it needs the showcase
download:

- every file is present and has the listed SHA-256;
- every panorama decodes;
- every listed model loads, is in the catalogue and has the triangle count given there;
- every `.rmat` file in `assets/materials` loads.

It prints what is wrong and fails if anything is.

`just gen-assets` regenerates the committed lighting maps (`studio*`, `pbr_env*`) and the
normal map `pbr_normal.tga`.

## Your own files

| Put it in | As | It appears |
|---|---|---|
| `assets/models/` | `name.glb`, or a folder `name/` holding `name.gltf` | In the window's models, before the test charts |
| `assets/panoramas/` | `name.hdr` | Under `N`, after the listed ones, in name order |
| `assets/materials/` | `name.rmat` | Under `Y`, in name order |

A loose `.gltf` directly in `assets/models` is not listed; those there are test fixtures.
A file anywhere else opens with `--gltf PATH`, and the window also takes
[dropped files](viewer.md).

## .rmat materials

One key and its value per line. `#` starts a comment anywhere on a line. Texture paths
are relative to the `.rmat` file, must not be absolute, and cannot contain spaces or `#`.

```text
# Varnished floorboards.
metallic 1.0
roughness 1.0
clearcoat 0.6
clearcoat_roughness 0.15
tiling 2
base_color_texture ../textures/library/wood_floor_diff_1k.jpg
arm_texture ../textures/library/wood_floor_arm_1k.jpg
normal_map_texture ../textures/library/wood_floor_nor_gl_1k.jpg
```

| Key | Value | Meaning |
|---|---|---|
| `base_color` | three numbers, 0 to 1 | Red, green, blue |
| `metallic` | 0 to 1 | Metalness |
| `roughness` | 0 to 1 | Perceptual roughness |
| `env_specular` | 0 to 1 | Scale of the environment's reflections |
| `clearcoat` | 0 to 1 | Strength of a varnish over the surface |
| `clearcoat_roughness` | 0 to 1 | Roughness of the varnish |
| `tiling` | 0 or more | How often the textures repeat across a model in the window; 0 follows the model's own coordinates |
| `base_color_texture` | path | Base colour, read as sRGB |
| `metallic_roughness_texture` | path | glTF layout metallic-roughness map |
| `arm_texture` | path | Takes the place of the above where the map also holds occlusion in red; `metallic` and `roughness` multiply it, so set both to 1 |
| `normal_map_texture` | path | Tangent-space normal map |
| `ibl_manifest` | path | An `.ibl` environment; at most one |

Textures may be TGA, PNG, JPEG, WebP or KTX2; the file extension `.tga` selects the TGA
reader, and anything else is recognised by its content. Numbers outside their range are
clamped and noted in the log. An unknown key, a missing or surplus value, a number that is
not finite or an unreadable texture rejects the whole file.

## The panorama list

`assets/panoramas.txt` sets the order of the panoramas and how each is shown. A line is:

```text
name | exposure | height | what is there
```

| Field | Meaning |
|---|---|
| `name` | File name in `assets/panoramas` without `.hdr` |
| `exposure` | Multiplies the exposure the window finds by itself; above 0 |
| `height` | How high the picture counts as taken from, in radii of the model: lower shows more sky, higher makes the surroundings larger and bends walls less. 0 means it shows only a sky, and the model gets a plain ground |
| `what is there` | Description |

Empty lines and lines starting with `#` are skipped. All four fields are needed, and one
malformed line makes the whole list ignored, with a warning. A panorama that is not listed
gets exposure 1 and height 2. The tests require every listed panorama to be in the
showcase manifest, so leave your own unlisted if you contribute changes.

## The model catalogue

`assets/models/catalogue.txt` sets the order of the models, the sections of the window's
list, how each model is first seen and the tables in
[sample models](sample-models.md#catalogue).

```text
[Section title]
> One line of text for the section.
Name | triangles | licence | view | what to look at
```

`Name` is the file name without extension. All five fields are needed; `view` may be
empty, or hold any of these, separated by spaces:

| Setting | Meaning |
|---|---|
| `yaw=` | Degrees; 0 looks at the front |
| `pitch=` | Degrees; negative looks down |
| `zoom=` | How many times closer than what shows all of the model; above 0 |
| `at=x,y,z` | Point looked at, from the middle of the model, in radii of it |
| `distance=` | Distance from that point in radii, in place of `zoom`, for views from inside |

Empty lines and lines starting with `#` are skipped. Models that are not listed come
before the last section. A malformed line, or an entry before the first section, makes
the whole catalogue ignored, with a warning.

After editing, run `just catalogue` to rewrite the tables. The catalogue lists exactly the
downloaded models: the tests fail if one is missing, if there is an extra entry or if the
tables are out of date.

## Licences

The sample assets are downloaded from their sources and are not redistributed by this
repository. Each model's licence and authors are in the
[catalogue tables](sample-models.md#catalogue); the panoramas and material textures are
from [Poly Haven](https://polyhaven.com) and are CC0. JetBrains Mono is under the SIL Open
Font License ([`assets/fonts/OFL.txt`](../assets/fonts/OFL.txt)).
