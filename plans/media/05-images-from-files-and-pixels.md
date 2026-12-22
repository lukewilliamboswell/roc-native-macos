---
title: Show an image from a file handle or from the app's own pixels
area: media
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give the host's handle table a kind for each resource", "Give each element kind one file for its view, attributes and events", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Replace workers with Mandelbrot, a fractal explorer", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/main.roc, host/elements/Assets.swift, host/elements/AssetImageKind.swift, host/drawing/Images.swift (new), host/elements/RasterImageKind.swift (new), host/elements/ElementRegistry.swift, host/effects/Files.swift, host/driver/Spec.swift, host/app/Host.swift, host/interfaces.json, host/tests/RasterStoreModelTests.swift (new), models/raster_store.qnt, tests/star/raster/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/search-config.tsv, docs/releases/, tests/apps/assets, examples/starter, examples/mandelbrot, cli/Bundle.roc]
---

An app can preview a photo the user picked or dropped, and draw pixels that a worker job computed, such as a heatmap or a thumbnail. Today the only picture an app can show is a file it ships: `Ui.asset_image` takes a name inside `assets/` (`platform/Ui.roc:666-671`), the host reads it with `NSImage(contentsOfFile:)` and keeps it for the process's life (`host/elements/Assets.swift`), and a name that isn't there stops the app. A `File` handle can be read, digested and saved, but no view shows one.

## Proposed API

```roc
## Pixels the host holds, ready to draw. The page has a handle and never
## the pixels. Immutable; released when the last copy goes.
Raster :: { ... }.{
	## The size in pixels.
	size : Raster -> { width : U32, height : U32 }
}

## What the file holds. `Picture`: any format macOS reads. `Rgba`: pixels
## that a worker job wrote, 8-bit sRGB, straight alpha, four bytes a pixel in
## RGBA order, rows from the top, with nothing before or after them. Each side
## is 1 to 8,192.
ImageFormat : [Picture, Rgba({ width : U32, height : U32 })]

## How a file is decoded. The picture is scaled down, keeping its shape,
## until its longer side is at most `longest_side` pixels (clamped to 16..8,192).
DecodeProps := { format : ImageFormat ?? Picture, longest_side : U32 ?? 2048 }

## `WrongSize`: the file isn't exactly `width * height * 4` bytes, or a side
## is out of range. `TooManyImages`: the app holds 64 decoded images.
DecodeError : [Unreadable, UnsupportedFormat, WrongSize, DecodeFailed, TooManyImages]

## Make a file ready to draw, off the main thread, upright (its EXIF
## orientation applied).
decode_image : Engine.File, DecodeProps -> Engine.Ask(Raster, DecodeError)

ImageSource : [NoImage, RasterImage(Raster)]

## As `AssetImageProps`, with how scaled pixels are drawn: `Smooth`, or
## `Nearest` to keep each pixel a hard square.
RasterImageProps := {
	label : Str ?? "",
	scaling : ImageScaling ?? Fit,
	interpolation : [Smooth, Nearest] ?? Smooth,
	width : Length ?? Auto,
	height : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

raster_image : Signal(ctx, ImageSource), RasterImageProps -> Elem(ctx)
```

```roc
Engine.watch_latest(cells.picked.signal(), |file| [Ui.decode_image(file, {})], Engine.react(|_, decoded| [cells.preview.set(decoded.map_ok(RasterImage) ?? NoImage)]))

Ui.raster_image(cells.preview.signal(), { label: "Preview", width: Fixed(320) })
```

Pixels that an app computes are written by a worker job into a file, with
`Files.build!` and `append!`, and are shown in the same way:

```roc
[Ui.decode_image(heatmap.pixels, { format: Rgba({ width: 512, height: 512 }) })]
```

`Raster`, `decode_image` and `ImageSource` are Windows' names (`platform/Ui.roc:2380-2438` in `roc-native-windows`). Four things differ:

- The view is `raster_image`, because `Ui.image` is already the SF Symbol builder here (`platform/Ui.roc:631`).
- `decode_image` takes `longest_side`. ImageIO can decode straight to a smaller size without holding the full picture in memory, so a 48-megapixel photo is not too large here as it is under Windows' 8,388,608-pixel limit.
- Windows' pure `raster` takes a `List(U8)` on the page. It is left out, because the pixels would be computed, held and copied on the UI thread. An app's pixels are computed in a job, and a file is what a job hands over.
- Windows' `Unavailable`, `TimedOut` and `Refused` are gone: ImageIO is always available, cancelled decodes from `watch_latest` are dropped cleanly, and the 64-image cap has `TooManyImages`.

## Host work

*The view.* `ui-raster-image` is implemented in `host/elements/RasterImageKind.swift` (registered in `ElementRegistry`) beside `host/elements/AssetImageKind.swift`, sharing `Picture` (`host/elements/Assets.swift`) given a `CGImage?` in place of an asset name. Its natural size is the raster's pixel size in points (`1 px = 1 pt`), `interpolation` sets `NSGraphicsContext.current?.imageInterpolation` (`default` vs `none`), and `RasterImageKind` implements `ElementKind`'s `dump`, `locators` (`["raster-image"]`), and `matches` (matching by `label`) so `Dump.swift` and `Spec.swift` contain no view-class or element-name switch (`expect-probe` locates the `Picture` via `ElementKind.matches(locator: "raster-image", ...)`). When `ImageSource` switches to `NoImage` or a new `Raster`, or when the view unmounts (`detach`), it releases its `CGImage` and slot reference immediately so pixel memory does not accumulate across updates.

*Decoding.* `decode_image` is a `SERVICE_FX` request (`345`, recorded in `docs/wire-numbers.adoc`) with `.free` `Authority` in `ServiceTable`, answered once with the raster's token in the answer's handle list. On `@MainActor`, the host resolves the file token to its `FileEntry` and clamps `longest_side` to `16...8192`. The rest runs on the file jobs' queue (`host/effects/Files.swift`).

A `Picture` is read through a `CGDataProviderCreateDirect` whose callback reads the entry at an offset with its version check. So a whole file, a range of one and bytes in memory take one path, none needs a file system path, and nothing is read into memory whole. `CGImageSourceCreateWithDataProvider` and `CGImageSourceCreateThumbnailAtIndex` decode it, with `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform`, `kCGImageSourceShouldCacheImmediately` (so that the first draw decodes nothing on the main thread) and `kCGImageSourceThumbnailMaxPixelSize`.

For `Rgba`, the queue checks the sides (`1...8192`) and the exact size in `UInt64`, reads the bytes once into a `CFData`, and makes the `CGImage` over them (`bytesPerRow = width * 4`, sRGB, `CGImageAlphaInfo.last`). A picture with a longer side than `longest_side` is drawn smaller into a new one.

Missing, unreadable or changed files answer `Unreadable`; unsupported containers answer `UnsupportedFormat`; truncated, empty or corrupt ones answer `DecodeFailed`. Answers hop back to `@MainActor` via `Host.answer` only if the request ID is still tracked in `Requests`; cancelled decodes release any minted slot before returning.

*Handles.* A raster is a page `HandleTable` resource (`HandleKind.raster = 86`, recorded in `docs/wire-numbers.adoc`) capped at `64`, retired through `roc_dealloc` on the main thread. A view's attribute is its token, so showing a raster in a second view, or again after an update, sends a number.

*Formats.* PNG, JPEG, HEIC, TIFF, GIF (first frame), BMP, and WebP via ImageIO; PNG, JPEG, and HEIC are covered by specs.

*The catalog.* `ImageIO` (`/System/Library/Frameworks/ImageIO.framework/Versions/A/ImageIO`) joins `host/interfaces.json` with `CGImageSourceCreateWithDataProvider`, `kCGImageSourceShouldCacheImmediately`, `CGImageSourceCreateThumbnailAtIndex`, `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform`, and `kCGImageSourceThumbnailMaxPixelSize`. `CoreGraphics` gains `CGImageCreate`, `CGDataProviderCreateDirect`, `CGDataProviderCreateWithCFData`, and `kCGColorSpaceSRGB`; `CoreFoundation` joins if the audit names `CFDataCreate`. All symbols use developer.apple.com documentation as evidence.

## Modelling

*Quint.* `models/raster_store.qnt` (`module raster_store_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models the raster table against Roc references, views, and the decode queue. State: each slot (free, held) with generation, Roc ref presence, views displaying it, decode requests (in flight, posted, cancelled), and answers waiting for `@MainActor`. Actions: `decodeRequested`, `decodePosted`, `decodeFinished`, `decodeFailed`, `cancelRequest`, `rocReleased`, `showRaster`, `hideRaster`, and `unmountView`. Invariants:

- a slot is freed exactly once, only when Roc has released it and no view displays it;
- a view never draws a freed slot, and a stale generation token resolves to nothing;
- a cancelled decode leaves no slot held;
- at most 64 slots are held, and the 65th decode answers `TooManyImages`;
- an answer enters Roc only while its request is tracked.

Witnesses: `rocReleasedWhileViewShowsTest`, `decodeFinishedAfterDisposeTest`, `sixtyFifthDecodeRefusedTest`, and `slotReusedWhileStaleTokenInBatchTest`. `host/tests/RasterStoreModelTests.swift` replays traces against `HandleTable` + `ImageStore` with a stub decoder, restates all four witnesses, and runs a seeded walk.

Because decoding runs on the file queue, captures validate the model (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `decodeRequested`, `cancelRequest`, `decodeFinished`, `decodeFailed`, `rocReleased`, `showRaster`, `hideRaster`, and `unmountView`. The file queue records `decodePosted`.
2. The decode answer crossing splits into `decodePosted` and `decodeFinished`/`decodeFailed`. Slot mint/release also appear in `models/handle_table.qnt`.
3. `CAP = 64` is a `const` bound, and `restore` and `matches` are defined.
4. Captures come from `tests/apps/assets`, Music's cover spec, Mandelbrot's specs, and a threaded `host/tests/` cancellation race.

*roc-star.* `tests/star/raster/correctness.roc`: a request encodes each `ImageFormat` with its exact sides and `longest_side` clamped to `16..8192`; every error byte maps to its tag; `Raster.size` returns the sides the host answered. There is no work on the page that grows with the pixels, so it has no performance suite.

## Tests

- `(files "tests/fixtures/photo.jpg")` feeds `decode_image`; `expect-dump` reports pixel dimensions and frame.
- `expect-probe` adds `(raster-image "label")` beside `(surface "label")` to probe pixels of decoded PNGs and of pixels a job wrote.
- `tests/apps/assets` hosts specs for PNG with alpha, EXIF-rotated JPEG (verifying upright dimensions/pixels), HEIC, a text file renamed `.png` (`UnsupportedFormat`), a truncated JPEG (`DecodeFailed`), a picture in a range of a larger file, `Rgba` pixels from a job, one byte too few (`WrongSize`), and holding 64 rasters then requesting a 65th (`TooManyImages`).
- `examples/starter` gets a spec dropping a song with matching cover image; `examples/mandelbrot` specs probe inside and outside the set via `(raster-image ...)`.

## Documentation

- `docs/ui.adoc`, "Builders" and new "Raster images" (reference): `raster_image`, `RasterImageProps`, `decode_image` (`ImageFormat`, the RGBA layout, sides of `1..8192`, `longest_side` `16..8192`, 64-image cap, errors).
- `docs/media.adoc` gains "Show a picture the user chose" (Music cover) and "Show a picture the app computed" (Mandelbrot).
- `docs/architecture-services.adoc`, "Assets" (explanation): decode queue, `HandleTable` raster lifetime, and a Mermaid slot lifecycle diagram. `docs/architecture-build.adoc`: `ImageIO` catalog entry.
- `docs/specs.adoc`, "Locators" (reference): `(raster-image "label")`.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `345`, `HandleKind` `86`.
- `docs/search-config.tsv`: add `raster_image`, `decode_image`.
- Release notes: "`Ui.raster_image` shows a picture that `Ui.decode_image` made ready from a file, or from pixels that a worker job computed."

## Examples

Music (`examples/starter`) pairs cover images beside songs. A song with none gets a two-colour gradient that a job computes with `logic/Cover.roc` and writes to a file. `examples/starter/tests/star/correctness.roc` checks its bytes, and `perf.roc` checks `16x16` to `256x256` with `max_growth: Linear`.

Mandelbrot (`examples/mandelbrot`): a band's job writes its pixels to a file, and the answer is the file with the band's place. The page asks for each band's `decode_image` and shows it in its own `Ui.raster_image` behind the overlay `Ui.surface`. It keeps 20 bands, and a band of the fine pass replaces the coarse one, so at most 40 images are live. The pixel runs and marks of `logic/Runs.roc` go. `examples/mandelbrot/tests/star/correctness.roc` checks 4 bytes per pixel and opaque colours; `perf.roc` checks `64` to `16_384` pixels with `max_growth: Linear`.

## Decisions

- **No separate `Grants.image_codecs`**: `Engine.File` already authorizes reading that file, packaged assets are bundled by the app, and ImageIO needs no extra macOS consent or grant, so `decode_image` uses `.free` `Authority` in `ServiceTable`.
- **Use ImageIO thumbnail API rather than `NSBitmapImageRep`**: `NSBitmapImageRep` decodes full 48 MP photos (~190 MB) before scaling and ignores EXIF orientation, whereas `CGImageSourceCreateThumbnailAtIndex` downscales and rotates in one pass.
- **Show first frame of animated GIFs**: Animated image playback is left out until an example needs it.

## Performance

- **What can grow:** Pixels of an image (up to 8,192 a side), images held (up to 64) and views showing them. An update that changes no picture must send and copy no pixels.
- **Record:** The specs of `tests/apps/assets`, Music's cover spec, Mandelbrot's, and a scenario in `bench/app` with images of 64, 512 and 2,048 pixels a side and with 1, 16 and 64 of them.
- **Expected cost:** All reading, copying and decoding is off the main thread, and the page has a token. A turn that shows a picture has the same command bytes, page allocations and main thread work at each size. An answer is one request and one turn, with one `image-decode`. An unrelated click sends nothing about a picture.
- **Look for:** Pixels in a turn's allocations. A picture decoded again when it is first drawn, or once for each view. A picture decoded at full size and then scaled, or an old `CGImage` kept after a swap.
- **Queries:** `turns`, `syncs`, `effects`, `allocations`, `resources` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Raster`, `ImageFormat`, `DecodeProps`, `DecodeError`, `decode_image`, `ImageSource`, `RasterImageProps`, and `raster_image`, with `SERVICE_FX` `345` and `HandleKind` `86` recorded in `docs/wire-numbers.adoc` (`.free` `Authority`).
- [ ] `host/drawing/Images.swift` and `host/elements/RasterImageKind.swift` (registered in `ElementRegistry`, sharing `Picture` in `host/elements/Assets.swift` with `AssetImageKind.swift` and implementing `ElementKind` `dump`, `locators`, and `matches`) decode files off `@MainActor` (read at offsets, EXIF transform, `16..8192` scaling), make `Rgba` files into sRGB straight-alpha `CGImage`s there too, release dropped `CGImage`s on unmount/swap, and catalog `ImageIO` / `CoreGraphics` symbols in `host/interfaces.json`.
- [ ] `models/raster_store.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/RasterStoreModelTests.swift` and capture validation (`blueprint run check -- models`) pass.
- [ ] `tests/star/raster/correctness.roc`, `examples/starter` and `examples/mandelbrot` `roc-star` suites, and all specs in `tests/apps/assets`, `examples/starter`, and `examples/mandelbrot` pass (`cli/Bundle.roc` regenerated).
- [ ] The image scenario of `bench/app` shows that turns, command bytes and page allocations are `constant` in the pixels.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-services.adoc`, `docs/architecture-build.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Raster images"), `platform/Ui.roc:2380-2438`, `:2581` (`Raster`, `raster`, `decode_image`, `image`), `host/src/raster.rs`, `host/src/effects/images.rs` in `roc-native-windows`.
- https://developer.apple.com/documentation/imageio/cgimagesourcecreatewithurl(_:_:)
- https://developer.apple.com/documentation/imageio/cgimagesourcecreatewithdata(_:_:)
- https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)
- https://developer.apple.com/documentation/imageio/kcgimagesourcethumbnailmaxpixelsize
- https://developer.apple.com/documentation/imageio/kcgimagesourcecreatethumbnailwithtransform
- https://developer.apple.com/documentation/coregraphics/cgimage/init(width:height:bitspercomponent:bitsperpixel:bytesperrow:space:bitmapinfo:provider:decode:shouldinterpolate:intent:)
