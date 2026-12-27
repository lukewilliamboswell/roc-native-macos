---
title: Let a surface's shaders read textures of the app's own
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Give each element kind one file for its view, attributes and events", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites, "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/SurfaceShaders.swift, host/drawing/SurfaceMetal.swift, host/drawing/Drawing.swift, host/elements/Assets.swift, host/elements/Pictures.swift, host/elements/FilePictures.swift, host/effects/Files.swift, host/elements/DrawingSurfaceKind.swift, host/tests/ShaderTexturesModelTests.swift, models/shader_textures.qnt, tests/star/surface/, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/releases/, tests/apps/surface, examples/media-player, cli/Bundle.roc]
---

A shader can filter a photo the user picked, or tile a noise image the app ships. Today a stage reads one image, the surface's own previous or current frame (`[[texture(0)]]` in `ShaderSource.entry`, `host/drawing/SurfaceShaders.swift`), and `docs/architecture-media.adoc` lists "textures of the app's own" as deferred. Windows' `Ui.shader_view` takes two textures, each a packaged asset or its own pixels.

The app's own pictures are files. `Ui.file_image` shows the picture in a `File`, which a person gave or a job wrote, and a texture takes the same. A job that computes pixels, such as a table of colours, writes them as a BMP or TIFF.

## Proposed API

```roc
## A picture a shader reads: an image in the app's `assets/`, or the picture
## in a file that the user gave or a job made.
ShaderTexture : [AssetTexture(Str), FileTexture(File)]

## A texture under the name a stage reads it by, `p.NAME`. Names follow
## the rules of param names and share their namespace.
ShaderTextureBinding : { name : Str, texture : ShaderTexture }

ShaderProps := {
	warp : Stage ?? NoStage,
	composite : Stage ?? NoStage,
	params : List((Str, Number)) ?? [],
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

shader: cells.preview.signal().map(|photo| Shaders({ composite: Stage(duotone), textures: [{ name: "photo", texture: FileTexture(photo) }] }))
```

A stage reads a texture as a member of `Params`, beside the scalar numbers, and samples it with new helpers in `ShaderSource.header`:

- `tex(t, uv)`: sample `t` at `uv` (`0..1` from top-left) with linear/mipmapped filtering, clamped to edge. `tex_wrap(t, uv)` tiles it and `tex_nearest(t, uv)` reads unsmoothed nearest texels.
- `tex_size(t)`: `float2` size in pixels (`(1, 1)` while fallback is active).

Colours are premultiplied sRGB, matching `f.image`. A texture whose upload is pending reads as `(0, 0, 0, 0)` transparent.

Windows has two fixed slots, `texture` and `second_texture`, and one sampling mode per view (`platform/Ui.roc:2454-2484` in `roc-native-windows`). Here textures are named (`p.NAME`), matching how stages already read params by name, and each call chooses its sampling mode. Up to 4 bindings per surface allow art, noise tiles, and LUTs at once.

## Host work

`Params` is generated per stage program (`docs/architecture-media.adoc`, "Surface shaders", Programs), gaining one `texture2d<float>` member per binding bound at Metal texture slots `1...4` (leaving slot `0` for `f.image`). `MetalRenderer.program` keys the compile cache by stage, param names, texture names, and source, never by the texture pixels/paths themselves, so swapping a photo never recompiles a pipeline.

- Wire format (`shader-textures`): `platform/Ui.roc` emits `shader-textures` as one line per binding: `NAME asset ESCAPED_PATH` or `NAME file HANDLE`, with the handle as `Ui.file_image` sends it. Percent-escaping `\n`, `\r`, and `%` in `ESCAPED_PATH` guarantees a path containing a newline cannot forge a second binding line. On the host, more than `4` textures, an invalid name (`!ShaderSource.validName`), duplicate texture names, or any name colliding with `params` fails the stage at line `0` (`ShaderStatus.Failed`), matching invalid params.
- Upload, caps, and mipmaps: Asset textures resolve via `Assets.lookup` (`host/elements/Assets.swift`; `fatal` if missing or unreadable). File textures come from `FilePictures` (`host/elements/FilePictures.swift`), which reads the header, refuses what a view refuses and makes at most 8,192 px on a side. A file that is no picture, or changed, leaves the transparent fallback and is reported as `Failed` at line `0` with the reason, and never with a path. On the queue where `FilePictures` decodes, the `CGImage` renders into a premultiplied BGRA `CGContext` and copies into a `.private`/`.shared` `MTLTexture` (`replace(region:mipmapLevel:withBytes:bytesPerRow:)`); if `width > 256 || height > 256`, the upload descriptor sets `mipmapped: true` and runs `MTLBlitCommandEncoder.generateMipmaps(for:)` before hopping back to `@MainActor`. While pending (or if allocation fails), the slot binds a shared `1 x 1` transparent fallback texture so Metal never binds `nil`.
- Pool, lifetime, and invalidation: `MetalRenderer` caches uploaded `MTLTexture`s keyed as `Pictures` keys them, by asset path or file version, with reference-counted surface users, capped at `64` live textures (evicting unused textures immediately and refusing excess uploads with `Failed` at line `0`). An increment of per-slot `uploadGeneration` on `setTextures` discards stale in-flight uploads completing on the decoding queue. A surface holds the `File` as a view of `Ui.file_image` does, and releases it and the `MTLTexture` cache entry when the last surface stops referencing it (Metal retains command-buffer-bound textures until GPU completion).

Everything on frames runs on `@MainActor` and never calls the engine. No library joins `host/interfaces.json` (Metal and Core Graphics are already present, and `MTKTextureLoader` is not used). Under Core Graphics (`(renderer cg)` or no Metal), shaders and textures are ignored.

## Modelling

*Quint.* A new `models/shader_textures.qnt` (`module shader_textures_rules`) models texture uploads and cache lifetimes: each surface's bindings (name + asset or file), each slot's upload state (none, in-flight on the decoding queue with generation, ready), `MetalRenderer`'s texture cache + surface refcounts, and Roc's handle presence. Actions: `setTextures`, `uploadPosted`, `uploadFinished`, `rocReleased`, and cache release in `leaveWindow`. Invariants:

- a frame binds a real texture only when its upload is ready at the current binding generation, and the `1 x 1` transparent fallback until then;
- an upload finishing for a changed/cleared binding is discarded and binds nothing;
- a file stays alive while any surface names it, and frees once Roc and the last surface release it;
- a cached texture is evicted only after its last surface stops referencing it and never while a frame in flight reads it;
- swapping a texture's image never triggers a program recompile.

Witnesses: `fileSwappedWhileUploadInFlightTest`, `rocReleasesFileStillSampledTest`, and `sharedAssetTextureOneSurfaceUnmountsTest`. A new `host/tests/ShaderTexturesModelTests.swift` has matching cases with a stub uploader.

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `setTextures`, `uploadFinished`, and `rocReleased`. The decoding queue records `uploadPosted` once the `MTLTexture` is populated.
2. Upload splits into `uploadPosted` (decoding queue) and `uploadFinished` (`@MainActor`).
3. `MAX_TEXTURES = 4` and `MAX_CACHED_TEXTURES = 64` join `const` bounds.
4. Captures come from `tests/apps/surface`, Music's `shaders.scm`, and a threaded `host/tests/` test swapping textures while uploads post.

*roc-star.* `tests/star/surface/correctness.roc` adds targets for `shader-textures`: one line per binding in order with exact names/paths; paths containing `\n` or `\r` are escaped so they never forge extra lines; empty list omits the attribute. `tests/star/surface/perf.roc` includes texture bindings in the params/scene workload with `max_growth: Linear`.

## Tests

- `tests/apps/surface` (Metal specs with a 2x2 four-colour PNG fixture and a BMP that a job wrote): `tex_nearest` probes each quadrant, `tex` probes linear blend, swapping one `File` for another keeps `:shader running` with zero recompile, 5 bindings report `Failed` at line `0`, duplicate/param-colliding names report `Failed` at line `0`, and `(renderer cg)` draws marks cleanly ignoring textures.
- `examples/media-player`'s `shaders.scm` probes the `Duotone` preset on Metal.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): `ShaderTexture`, `ShaderTextureBinding`, `ShaderProps.textures`, limit of 4, shared param namespace, premultiplied sRGB, transparent fallback before ready, and `tex`/`tex_wrap`/`tex_nearest`/`tex_size`.
- `docs/media.adoc` gains "Filter a picture with a shader" (how-to) quoting Music's `Duotone`.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Surface shaders" (explanation): `shader-textures`, async upload + mipmap generation, cache refcounting, and removing "textures of the app's own" from Deferred.
- Release notes: "A surface's shaders can read up to four textures, each a packaged image or the picture in a file."

## Examples

Music (`examples/media-player`) is the home. A preset can reference bundled textures (noise/grain) or the current song's cover, a `File`, adding a `Duotone` built-in preset and texture controls in the preset editor. `logic/Preset.roc` bumps its format version while still loading previous preset files. `examples/media-player/tests/star/correctness.roc` checks round-trip serialization, backwards compatibility, and error reporting for a 5th or duplicate texture name. `cli/Bundle.roc` regenerates via `blueprint run check -- tool --update`. Music's README gains no section.

## Decisions

- **Ship `AssetTexture` and `FileTexture` together**: Both share the upload/caching pipeline.
- **Generate mipmaps for textures larger than 256 px a side**: Run `MTLBlitCommandEncoder.generateMipmaps(for:)` during off-thread upload for textures `> 256` px and sample with `mip_filter::linear` to prevent minification shimmer on high-res photos.
- **Escape newlines in `shader-textures`**: Percent-escape `\n`, `\r`, and `%` in asset paths inside `platform/Ui.roc` so arbitrary paths cannot inject extra binding lines.

## Performance

- **What can grow:** Textures a surface (up to 4), cached textures (up to 64), their pixels and the surfaces sharing them. A param change must not upload or compile anything.
- **Record:** The texture specs of `tests/apps/surface`, Music's `shaders.scm`, the roc-star suite `tests/star/surface/perf.roc`, and a scenario in `bench/app` with 1, 16 and 64 surfaces that share and swap textures.
- **Expected cost:** One upload for each distinct picture, off the main thread. Swapping pictures compiles nothing. A changed param sends the params and no pixels. A file is named by its handle, so no pixel is in a turn.
- **Look for:** Upload or mipmaps repeated for each surface or update. A texture evicted and uploaded again as a signal toggles. The same file uploaded once for each surface.
- **Queries:** `frames`, `syncs`, `turns` (command bytes), `resources` and `transitions` (`uploadFinished`). `idle_work` gains `shader-compile`, `texture-upload` and `texture-upload-bytes`, for the window of the surface that asked first, and `samples` gains `texture_bytes`, what the cache holds.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `ShaderTexture`, `ShaderTextureBinding`, and `ShaderProps.textures`, escaping asset paths in `shader-textures` so newlines cannot forge bindings.
- [ ] `host/drawing/SurfaceShaders.swift`, `host/drawing/SurfaceMetal.swift`, and `host/drawing/Drawing.swift` bind textures at `[[texture(1..4)]]`, enforce max 4 textures and shared param namespace, upload with mipmaps (`> 256` px) off `@MainActor`, bind a `1x1` transparent fallback until ready, discard stale generations, and cap/release cached `MTLTexture`s cleanly.
- [ ] `models/shader_textures.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 3 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/ShaderTexturesModelTests.swift` and `blueprint run check -- models` pass.
- [ ] `tests/star/surface/{correctness,perf}.roc`, `examples/media-player/tests/star/correctness.roc`, `tests/apps/surface` texture specs, and `examples/media-player` `shaders.scm` pass (`cli/Bundle.roc` regenerated).
- [ ] The scenario of `bench/app` has one `texture-upload` for each distinct picture at every number of surfaces, and no `shader-compile` after a swap or a changed param.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views"), `platform/Ui.roc:2454-2484` (`ShaderTexture`, `texture`, `second_texture`, `sampling`), `host/src/shader/d3d.rs` in `roc-native-windows`.
- https://developer.apple.com/documentation/metal/mtltexture/replace(region:mipmaplevel:withbytes:bytesperrow:)
- https://developer.apple.com/documentation/metal/mtlblitcommandencoder/generatemipmaps(for:)
- https://developer.apple.com/documentation/metal/mtlrendercommandencoder/setfragmenttexture(_:index:)
