---
title: Let a surface's shaders read textures of the app's own
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Show an image from a file handle or from the app's own pixels", "Run a surface's shaders when it is paced on demand", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/SurfaceShaders.swift, host/SurfaceMetal.swift, host/Drawing.swift, host/Assets.swift, host/Images.swift, host/tests/, models/surface_frames.qnt, tests/star/surface/, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

A shader can filter a photo the user picked, or tile a noise image the app ships. Today a stage reads one image, the surface's own previous or current frame: the fragment function is given a single texture at index 0 (`host/SurfaceShaders.swift:182`), and `docs/architecture.adoc:596` lists "textures of the app's own" as deferred. Windows' `Ui.shader_view` takes two textures, each a packaged asset or a raster.

## Proposed API

```roc
## A picture a shader reads: an image in the app's `assets/`, or a raster
## (a decoded file, or the app's own pixels).
ShaderTexture : [AssetTexture(Str), RasterTexture(Raster)]

## A texture under the name a stage reads it by, `p.NAME`. Names follow
## the rules of param names and share their namespace.
ShaderTextureBinding : { name : Str, texture : ShaderTexture }

ShaderProps := {
	warp : Stage ?? NoStage,
	composite : Stage ?? NoStage,
	params : List(ShaderParam) ?? [],
	## At most 4.
	textures : List(ShaderTextureBinding) ?? [],
}
```

```roc
duotone =
	\\float4 composite(Frame f, Params p) {
	\\    float4 photo = tex(p.photo, f.uv);
	\\    float grey = dot(photo.rgb, float3(0.299, 0.587, 0.114));
	\\    return opaque(mix(float3(0.1, 0.0, 0.3), float3(1.0, 0.9, 0.6), grey));
	\\}

shader: cells.preview.signal().map(|raster| Shaders({ composite: Stage(duotone), textures: [{ name: "photo", texture: RasterTexture(raster) }] }))
```

A stage reads a texture as a member of `Params`, beside the numbers, and samples it with new helpers in the header:

- `tex(t, uv)`: the texture at `uv`, 0 to 1 from its top-left corner, smoothed, with the nearest edge beyond it. `tex_wrap(t, uv)` tiles it and `tex_nearest(t, uv)` reads one texel unsmoothed.
- `tex_size(t)`: its size in pixels.

Colours are premultiplied and sRGB-encoded, as `f.image` is. A texture that isn't ready yet reads as transparent.

Windows has two fixed slots, `texture` and `second_texture`, and one sampling mode a view (`platform/Ui.roc:2454-2484` there). Here textures are named, because the stage is source the app writes and already reads its params by name, and sampling is chosen at each read. Four is the limit so a visualizer can hold art, a noise tile and a lookup table at once.

## Host work

`Params` is generated for each program (`docs/architecture.adoc`, "Surface shaders", Programs). It gains one `texture2d<float>` member per binding, bound at texture indices 1 to 4 after the image at 0. The program cache is already keyed by stage, params and source; the texture names join the key, and the pictures behind them don't, so swapping a photo never recompiles.

- *The wire.* A new `shader-textures` attribute on `ui-surface`, one `NAME asset PATH` or `NAME raster TOKEN` a line. More than four, a bad or repeated name, or a name that is also a param fails the stage at line 0, as a bad param does.
- *Loading.* An asset texture is found by the asset lookup and decoded once; a name that isn't in `assets/`, or isn't an image, stops the app, as `Ui.asset_image` does. A raster texture is the raster's `CGImage`. Either is drawn into a premultiplied BGRA bitmap and copied into an `MTLTexture` (`replace(region:…)`) on the file jobs' queue, then handed to the main thread. Until then the stage reads a 1 × 1 transparent texture.
- *Lifetime.* The renderer keeps textures by asset name or raster token while a surface names them, and lets them go with the last one. A raster a texture uses stays alive in the host until then, whatever Roc does with its handle, as a loaded audio file does (`docs/ui.adoc`, "Audio", Commands).
- *Size.* A side over 8,192 pixels can't occur: that is the raster limit.

Everything a frame does stays on the main thread and never calls the engine. No library is new: the upload uses Metal and Core Graphics, which are in the catalog, and MetalKit's loader is not used. `host/interfaces.json` gains only what the audit names.

With Core Graphics a surface draws without shaders, so textures are ignored there.

## Modelling

*Quint.* `models/surface_frames.qnt`, which "Run a surface's shaders when it is paced on demand" adds, gains texture loading. The new state is each surface's bindings (a name and an asset or a raster), each binding's upload (none, in flight on the file queue, ready), the renderer's kept textures with the surfaces using each, and whether Roc still holds each raster. The new actions are `setTextures`, `uploadPosted`, `uploadFinished`, `rocReleased` and the release inside `leaveWindow`. The invariants:

- a frame binds a texture only when its upload is ready, and the 1 × 1 transparent one until then;
- an upload that finishes for a binding the surface has since changed is discarded and binds nothing;
- a raster stays alive in the host while any surface names it, whatever Roc has released, and is freed once the last one lets go;
- a kept texture is released with its last user and never while a frame in flight reads it;
- changing a texture's picture never recompiles the program.

Witness runs to keep: a raster swapped while its upload is in flight, Roc releasing a raster a surface still samples, and two surfaces sharing one asset texture with one of them unmounted. `host/tests/SurfaceFramesModelTests.swift` gains cases of the same names, with a stub upload.

The model is validated from captures, as "Run a surface's shaders when it is paced on demand" sets out, and this issue adds one crossing to it:

1. The main thread records `setTextures`, `uploadFinished` and `rocReleased`. The file jobs' queue records `uploadPosted` once the texture is filled. The arguments are the surface's number, the binding's index, the binding's generation and the raster's slot.
2. An upload is split into `uploadPosted` on the queue, before the hop, and `uploadFinished` on the main thread, where the frame first binds the texture. The queue may wait under `lossless`.
3. The cap of four bindings a surface joins the model's constants.
4. Captures come from the texture specs of `tests/apps/surface` and from Music's `shaders.scm`, on a Mac with a Metal device, and from a threaded case in `host/tests/` that changes a surface's textures while uploads post.

*roc-star.* `tests/star/surface/correctness.roc` gains targets for the `shader-textures` text: for any bindings it has one line a binding, in order, with each name and asset path intact; a path with a newline can't forge a second binding; an empty list writes no attribute. The params workload in `tests/star/surface/perf.roc` gains bindings and stays `Linear`.

## Tests

The pictures are a four-colour 2 × 2 PNG in the fixture app's `assets/` and rasters built in Roc, so no spec reads a user's file. The stages are contrived, so the specs are in the surface fixture, `tests/apps/surface`. Music's `shaders.scm`, which already runs on Metal, gains the `Duotone` preset and a probe of its picture.

- A stage that returns `tex(p.tile, f.uv)` over the PNG: a Metal spec probes one pixel in each quadrant with `tex_nearest`, and the blend between two with `tex`.
- A spec binds a raster built with `Ui.raster` and swaps it for another, probing both, with `(expect-dump …)` showing `:shader running` throughout (no recompile error).
- A spec with five textures expects `Failed` at line 0.
- Under `(renderer cg)` the marks draw alone and the textures are ignored.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): a "Textures" paragraph (`ShaderTexture`, the limit of four, names sharing the params' namespace, colours premultiplied and sRGB-encoded, a transparent read until a texture is ready) and the four helpers in the helpers table.
- `docs/media.adoc` gains "Filter a picture with a shader" (how-to): bind a picture to a stage and read it with `tex`. Its code is Music's `Duotone` preset, and it links to the reference.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Surface shaders", Inputs (explanation): the attribute on the wire, where a texture is uploaded, and how long it lives. The Deferred list (`:593-597`) loses "textures of the app's own".
- Release notes: "A surface's shaders can read up to four textures, each a packaged image or a `Raster`."

## Examples

Music (`examples/starter`) is the home. A preset can name a texture: one of a few the app ships (a noise tile, a paper grain) or the cover of the song that is playing, which "Show an image from a file handle or from the app's own pixels" gives each song. A new built-in preset, `Duotone`, tints the cover in two colours that follow the music, and the preset editor shows a stage's textures beside its params.

What a reader learns from the new code: how a stage names a picture and reads it, that the same binding takes a packaged image or a raster the app holds, and that swapping the picture costs no recompile, so a cover can change with every song. The comments in `Duotone` say which line to change to filter another picture.

Music's preset format, `logic/Preset.roc`, gains the texture names and a new version. `examples/starter/tests/star/correctness.roc` checks that a preset with textures round trips through its file form, that a file from the previous version still reads, and that a fifth texture or a repeated name is reported against its field. No performance workload is added: a preset has at most four.

Music's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should asset textures land first, without rasters, if the image issue is late? Recommendation: yes if it comes to that; `AssetTexture` needs only `host/Assets.swift`.
- Mipmaps. A large photo sampled small will shimmer. Recommendation: generate mipmaps for any texture over 256 pixels a side (`MTLBlitCommandEncoder.generateMipmaps`) and let `tex` use them; it costs a third more memory.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views"), `platform/Ui.roc` (`ShaderTexture`, `texture`, `second_texture`, `sampling`), `host/src/shader/d3d.rs` in roc-native-windows.
- https://developer.apple.com/documentation/metal/mtltexture/replace(region:mipmaplevel:withbytes:bytesperrow:)
- https://developer.apple.com/documentation/metal/mtlblitcommandencoder/generatemipmaps(for:)
- https://developer.apple.com/documentation/metal/mtlrendercommandencoder/setfragmenttexture(_:index:)
