# Rendering

What the renderer draws and how it looks: materials, lights, shadows, transparency and
image quality. How a frame is put together is in [architecture.md](architecture.md), and
the keys that switch things are in [viewer.md](viewer.md).

- [Materials](#materials)
- [Sun and punctual lights](#sun-and-punctual-lights)
- [Surroundings](#surroundings)
- [Panoramas](#panoramas)
- [Backdrop and floor](#backdrop-and-floor)
- [Shadows](#shadows)
- [Transparency](#transparency)
- [Image quality](#image-quality)
- [Ambient occlusion and bloom](#ambient-occlusion-and-bloom)
- [Debug views](#debug-views)

## Materials

The base model is glTF metallic-roughness: a diffuse term and a Cook-Torrance specular
lobe with a GGX distribution and height-correlated Smith visibility. Which files and
extensions provide these values is in [gltf.md](gltf.md).

| Feature | What it does |
|---|---|
| Base colour, metallic-roughness | Factors and textures; the base colour is also multiplied by vertex colours |
| Normal mapping | Tangent space. A normal map is applied at full strength |
| Occlusion | Dims the light from the surroundings, not that of the sun or lamps |
| Emissive | Added on top; emissive strength takes it above white |
| Clearcoat | A second glossy dielectric layer that dims what is under it |
| Sheen | A cloth-like lobe |
| Specular, IOR | Control how much a non-metal reflects |
| Anisotropy | Stretches highlights along a direction |
| Iridescence | Thin-film colours, with a thickness map |
| Retroreflection | Sends the highlight back toward where the light comes from, as on road signs |
| Transmission, volume | Shows what is behind the surface, see [Transparency](#transparency) |
| Unlit | The base colour alone, without lighting |
| Double-sided | Back faces are drawn, with the normal turned round |

Anisotropy and iridescence change the highlights of the sun and the other lights. The
reflection of the surroundings ignores both.

Each texture slot may use either of two coordinate sets and have its own offset, rotation
and scale.

## Sun and punctual lights

The sun is the one light that casts shadows.

| The model's file has | Sun |
|---|---|
| No lights | A default sun from above and in front |
| A directional light | The first one |
| Only point and spot lights | None |

Up to eight further lights of the file (directional, point and spot) are shaded beside
the sun; any beyond that are ignored. They cast no shadows. Point and spot lights fall
off with the square of the distance and, if the light has a range, fade to nothing at it.
A spot fades smoothly between its inner and outer cone.

A panorama with a sun of its own replaces the sun, see [Panoramas](#panoramas).

## Surroundings

Image-based lighting supplies the light from all around. It uses two octahedral maps: an
irradiance map for diffuse light, and a mip chain prefiltered for rising roughness for
reflections, combined with an analytic approximation of the split-sum BRDF integral.
Without it (switched off, or its files cannot be loaded) a flat ambient light takes its
place.

Which maps light a model:

| Situation | Light from all around |
|---|---|
| Studio or night backdrop, and the terminal | The studio |
| Sky backdrop | A prebuilt open sky, `assets/textures/pbr_env.ibl` |
| A panorama is chosen | The panorama |

The **studio** is a dark room with softboxes: a broad key light in front and above, a
weaker fill, two narrow lights from behind that draw the edges of a model, and one
overhead. The maps are HDR, so the boxes show as highlights.

### Reflections indoors

A model hides part of the surroundings from itself, so that a glossy surface inside a
building does not mirror the lights outside. As a still model loads, the renderer builds
a coarse grid around it that records, for each cell, in which directions the model lets
it see out. A reflection that looks into the model is replaced in part by the light a
wall there would give.

This changes reflections only (clearcoat included), not diffuse light. Only opaque,
non-transmissive triangles block anything, so cut-outs and glass hide nothing, and a
model with any moving part blocks nothing at all.

## Panoramas

A 360-degree picture lights the model and can be the backdrop. How to load one is in
[viewer.md](viewer.md); the bundled set and its catalogue file are in
[assets.md](assets.md).

**Exposure.** A panorama is exposed for its sky, or, if that would make what its sun
lights too bright, for that. The catalogue and the exposure keys scale the result.

**Its sun.** A spot that stands far enough above the average, and gives a noticeable
share of the light, becomes the sun, with its direction, colour, strength and size. It is
taken out of the diffuse light and, if it is small, out of the reflections, so that it
does not light twice. A lamp or window too large for a highlight stays in the reflections
and the sun made from it lights diffusely only. A panorama with no such spot lights from
all around and casts no shadow.

**Standing on its ground.** The lower part of the picture is laid onto the floor as if it
had been taken from some height above the model, and the rest stands around the model at
a distance. The catalogue sets that height for each panorama, in model radii (2 if the
file is not listed). The model then stands on the photographed ground and shades it. A
panorama listed with height 0 shows only a sky and gets a plain ground whose colour fades
into the horizon.

**Moving the sun.** Turning it turns the whole panorama, so picture, reflections and light
stay in step. Raising or lowering it, between 2 and 88 degrees, moves the sun and its
glow over the sky and the reflections. A panorama without a sun, or with one too large to
take out, cannot have its light moved this way in the picture: at most the direction of
the light changes.

**Daylight.** Under an open sky (a small sun, with blue light from overhead), the colours
of the sky, the sun and the light on the model follow the sun's height: golden near the
horizon, white and blue high up. The photographed sky is scaled by how much a modelled
atmosphere ([Hillaire 2020](https://sebh.github.io/publications/egsr2020.pdf)) changes,
so its clouds stay. Exposure makes up for only part of a loss of light, so an evening is
darker than noon without being black. Lamps in a studio panorama change no colours.

## Backdrop and floor

The window draws scenery behind a model; the terminal does not.

| Backdrop | What is behind the model |
|---|---|
| Studio | A dark gradient |
| Sky | The open sky that lights the model, or the panorama |
| Night | A dark blue night gradient, with the studio's light |

The floor lies under the model. It shows the sun's shadow and a soft darkening where the
model touches it, dissolves a few model radii out, and fades away as the view sinks to
floor level or tips over the top. With the floor off, a panorama is shown as if far away
and nothing casts a shadow onto it.

## Shadows

**Soft shadows**, the default, draw a 512x512 depth map of a cube fitted around every
caster. The filter compares the surrounding texels against the receiving surface and
averages them, widening with the distance to the caster: edges are sharp where an object
touches what it shadows and soften further away, faster under a large lamp than under the
sun. A summary of the map in blocks lets fully lit points skip the filter. The cube grows
and shrinks in coarse steps and moves in whole texels, so edges do not crawl as an
animated model changes its bounds.

On a panorama's floor, the shadow is as dark, and takes the tint, that the sky leaves in
it.

`--hard-shadows` takes a single sample from a 1024x1024 map that covers a fixed area of
the scene around its origin. What lies outside that area is lit.

Cut-out materials cast shadows with holes. Blended materials cast only where they are at
least half opaque. The map is redrawn every frame for an animated model and once
otherwise.

## Transparency

- **Mask**: pixels below the cutoff write neither colour nor depth.
- **Blend**: tested against depth without writing it, drawn after everything opaque,
  farthest triangle first. The order is per triangle, so intersecting surfaces can sort
  wrongly.
- **Transmission**: after the opaque surfaces and the backdrop are drawn, the renderer
  takes a mipmapped copy of the frame. Transmissive surfaces look into it along the
  refracted ray; rougher ones read a blurrier level. Blended surfaces are composited over
  the result.

A volume bends the ray over its thickness and absorbs light by its attenuation colour and
distance. A surface without thickness is a thin wall that shifts the background only
slightly. Because the copy holds no glass, glass is not seen through glass, and
transmissive surfaces receive no shadow.

## Image quality

| Stage | Method |
|---|---|
| Coverage | 28.4 sub-pixel coordinates, 64-bit edge functions, top-left fill rule: shared edges have no gaps or double hits |
| Interpolation | Perspective-correct |
| Depth | Reverse-Z |
| Texture filtering | Trilinear over box-filtered mip chains, averaged in linear light for colour textures; anisotropic up to 16x where a sampler asks (see [gltf.md](gltf.md#images-and-samplers)) |
| Colour | Linear light in a float buffer |
| Tone mapping | A fitted ACES curve, then sRGB encoding |

**Anti-aliasing** is a filter over the finished image that finds edges by their contrast
in brightness and blends along them. It is on unless switched off.

**Supersampling** averages several samples in the light the display emits. It comes in two
forms:

- One frame drawn at twice the width and height and averaged 2x2 after tone mapping, for
  images up to 3840x2160. The window uses it for the first picture of a still model, and
  the terminal for still views with `--supersample`.
- Accumulation in the window while a view rests: up to 16 frames, each offset within a
  pixel, averaged one at a time.

When the window draws either of these, and what it lowers while the picture moves, is in
[viewer.md](viewer.md) and [performance.md](performance.md).

## Ambient occlusion and bloom

Both are window effects, off by default because they cost frame time.

**Ambient occlusion** darkens what nearby surfaces enclose. It works from the depth of the
opaque surfaces at half resolution, searching a small fraction of the model's size around
each point.

**Bloom** takes what is brighter than white, blurs it down and up a pyramid of halved
images, and adds a little of it back before tone mapping.

## Debug views

The debug views reuse the preparation, binning and visibility passes of the shaded frame,
so they show exactly what shading sees. They draw every surface as opaque.

| View | Shows |
|---|---|
| Albedo | Base colour texture, factor and vertex colour, unlit |
| Normals | The normal after normal mapping, as colour |
| Roughness and metalness | Roughness in green, metalness in blue |
| Wireframe | Triangle edges over a dim fill |
| Depth | Nearer is brighter |

**Clay** is the normal shading with every material replaced by one neutral grey, keeping
normal and occlusion maps, to show the lighting on its own.
