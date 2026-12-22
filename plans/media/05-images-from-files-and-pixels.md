---
title: Show an image from a file handle or from the app's own pixels
area: media
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give the host's handle table a kind for each resource", "Give each element kind one file for its view, attributes and events", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Replace workers with Mandelbrot, a fractal explorer", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/main.roc, host/elements/Assets.swift, host/elements/AssetImageKind.swift, host/drawing/Images.swift (new), host/elements/RasterImageKind.swift (new), host/elements/ElementRegistry.swift, host/effects/Files.swift, host/driver/Spec.swift, host/app/Host.swift, host/interfaces.json, host/tests/RasterStoreModelTests.swift (new), models/raster_store.qnt, tests/star/raster/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/search-config.tsv, docs/releases/, tests/apps/assets, examples/starter, examples/mandelbrot, cli/Bundle.roc]
---

An app can preview a photo the user picked or dropped, and draw pixels it computed itself, such as a heatmap or a thumbnail. Today the only picture an app can show is a file it ships: `Ui.asset_image` takes a name inside `assets/` (`platform/Ui.roc:666-671`), the host reads it with `NSImage(contentsOfFile:)` and keeps it for the process's life (`host/elements/Assets.swift`), and a name that isn't there stops the app. A `File` handle can be read, digested and saved, but no view shows one.

## Proposed API

```roc
## Pixels the host holds, ready to draw: decoded from a file, or copied
## from the app's bytes. Immutable; released when the last copy goes.
Raster :: { ... }.{
	## The size in pixels.
	size : Raster -> { width : U32, height : U32 }
}

## 8-bit sRGB, straight alpha, four bytes a pixel in RGBA order, rows
## from the top. Each side 1 to 8,192, and at most 8,388,608 pixels.
RasterProps : { width : U32, height : U32, rgba : List(U8) }

## `InvalidDimensions`: either side is 0 or above 8,192.
## `TooLarge`: `width * height` exceeds 8,388,608 pixels.
## `InvalidBytes`: `rgba` is not exactly `width * height * 4` bytes.
RasterError : [InvalidDimensions, TooLarge, InvalidBytes]

## Check the app's pixels and wrap them. Pure: nothing reaches the host
## until a view shows the raster.
raster : RasterProps -> Try(Raster, RasterError)

## How a file is decoded. The picture is scaled down, keeping its shape,
## until its longer side is at most `longest_side` pixels (clamped to 16..8,192).
DecodeProps := { longest_side : U32 ?? 2048 }

## `TooManyImages`: the app holds 64 decoded images.
DecodeError : [Unreadable, UnsupportedFormat, TooLarge, DecodeFailed, TooManyImages]

## Decode a picked or dropped file off the main thread, upright (its
## EXIF orientation applied).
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

`Raster`, `raster`, `decode_image` and `ImageSource` are Windows' names (`platform/Ui.roc:2380-2438` in `roc-native-windows`). Four things differ:

- The view is `raster_image`, because `Ui.image` is already the SF Symbol builder here (`platform/Ui.roc:631`).
- `decode_image` takes `longest_side`. ImageIO can decode straight to a smaller size without holding the full picture in memory, so a 48-megapixel photo is not `TooLarge` here as it is under Windows' 8,388,608-pixel limit; that limit applies only to pixels the app builds.
- The errors are two types. `raster` is pure and validates dimensions/bytes; decoding fails for I/O or container reasons.
- Windows' `Unavailable`, `TimedOut` and `Refused` are gone: ImageIO is always available, cancelled decodes from `watch_latest` are dropped cleanly, and the 64-image cap has `TooManyImages`.

## Host work

*Dimension and stride validation.* In `Ui.raster` (pure Roc), validate in deterministic order before any multiplication overflows `U32`:
1. If `width == 0 || height == 0 || width > 8192 || height > 8192`, return `Err(InvalidDimensions)`.
2. Compute `pixels = Num.to_u64(width) * Num.to_u64(height)` in `U64`; if `pixels > 8_388_608`, return `Err(TooLarge)`.
3. Compute `expected = pixels * 4` in `U64` (at most `33_554_432` bytes = 32 MiB); if `List.len(rgba) != expected`, return `Err(InvalidBytes)`.
Re-check these same bounds in the host's `bind_raster` command handler (calling `fatal` if a forged wire command violates them).

*The view.* `ui-raster-image` is implemented in `host/elements/RasterImageKind.swift` (registered in `ElementRegistry`) beside `host/elements/AssetImageKind.swift`, sharing `Picture` (`host/elements/Assets.swift`) given a `CGImage?` in place of an asset name. Its natural size is the raster's pixel size in points (`1 px = 1 pt`), `interpolation` sets `NSGraphicsContext.current?.imageInterpolation` (`default` vs `none`), and `RasterImageKind` implements `ElementKind`'s `dump`, `locators` (`["raster-image"]`), and `matches` (matching by `label`) so `Dump.swift` and `Spec.swift` contain no view-class or element-name switch (`expect-probe` locates the `Picture` via `ElementKind.matches(locator: "raster-image", ...)`). When `ImageSource` switches to `NoImage` or a new `Raster`, or when the view unmounts (`detach`), it releases its `CGImage` and slot reference immediately so pixel memory does not accumulate across updates (for example, Mandelbrot band redraws).

*Decoding.* `decode_image` is a `SERVICE_FX` request (`345`, recorded in `docs/wire-numbers.adoc`) with `.free` `Authority` in `ServiceTable`, answered once with the raster's token in the answer's handle list. On `@MainActor`, the host resolves the file token to its `FileEntry`, clamps `longest_side` to `16...8192`, and runs decoding on the file jobs' queue (`host/effects/Files.swift`). A file slice (`start > 0 || len < entry.size`) reads at most `32 MiB` (returning `TooLarge` past that, and `DecodeFailed` for 0 bytes) into `CFData` / `CGImageSourceCreateWithData`; whole files use `CGImageSourceCreateWithURL`. Both call `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform`, and `kCGImageSourceThumbnailMaxPixelSize`, verifying the resulting `CGImage` has `1 <= width, height <= 8192` (`DecodeFailed` otherwise). Missing/unreadable files answer `Unreadable`; unsupported containers answer `UnsupportedFormat`; truncated or corrupt streams answer `DecodeFailed`. Answers hop back to `@MainActor` via `Host.answer` only if the request ID is still tracked in `Requests`; cancelled decodes release any minted slot before returning.

*Handles and pixel binding.* A decoded raster is a page `HandleTable` resource (`HandleKind.raster = 86`, recorded in `docs/wire-numbers.adoc`) capped at `64`, retired through `roc_dealloc` on the main thread. A `Ui.raster` value holds its RGBA bytes in Roc; when a view first shows it, the builder sends the bytes once in a `SERVICE_CMD` (`346`, `.free` `Authority`) bound to that view, as Windows' `with_raster_binding` does (`platform/Ui.roc:2581` in `roc-native-windows`). The host copies the payload synchronously into a `CFData` (`bytesPerRow = width * 4`, `CGColorSpaceCreateWithName(kCGColorSpaceSRGB)`, straight RGBA `CGImageAlphaInfo.last`) so `CGImage` never aliases the transient command buffer.

*Formats.* PNG, JPEG, HEIC, TIFF, GIF (first frame), BMP, and WebP via ImageIO; PNG, JPEG, and HEIC are covered by specs.

*The catalog.* `ImageIO` (`/System/Library/Frameworks/ImageIO.framework/Versions/A/ImageIO`) joins `host/interfaces.json` with `CGImageSourceCreateWithURL`, `CGImageSourceCreateWithData`, `CGImageSourceCreateThumbnailAtIndex`, `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform`, and `kCGImageSourceThumbnailMaxPixelSize`. `CoreGraphics` gains `CGImageCreate`, `CGDataProviderCreateWithCFData`, and `kCGColorSpaceSRGB`; `CoreFoundation` joins if the audit names `CFDataCreate`. All symbols use developer.apple.com documentation as evidence.

## Modelling

*Quint.* `models/raster_store.qnt` (`module raster_store_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models the raster table against Roc references, views, and the decode queue. State: each slot (free, held) with generation, Roc ref presence, views displaying it, decode requests (in flight, posted, cancelled), and answers waiting for `@MainActor`. Actions: `decodeRequested`, `decodePosted`, `decodeFinished`, `decodeFailed`, `cancelRequest`, `rocReleased`, `showRaster`, `hideRaster`, `unmountView` and `bindPixels`. Invariants:

- a slot is freed exactly once, only when Roc has released it and no view displays it;
- a view never draws a freed slot, and a stale generation token resolves to nothing;
- a cancelled decode leaves no slot held;
- at most 64 slots are held, and the 65th decode answers `TooManyImages`;
- an answer enters Roc only while its request is tracked.

Witnesses: `rocReleasedWhileViewShowsTest`, `decodeFinishedAfterDisposeTest`, `sixtyFifthDecodeRefusedTest`, and `slotReusedWhileStaleTokenInBatchTest`. `host/tests/RasterStoreModelTests.swift` replays traces against `HandleTable` + `ImageStore` with a stub decoder, restates all four witnesses, and runs a seeded walk.

Because decoding runs on the file queue, captures validate the model (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `decodeRequested`, `cancelRequest`, `decodeFinished`, `decodeFailed`, `rocReleased`, `showRaster`, `hideRaster`, `unmountView`, and `bindPixels`. The file queue records `decodePosted`.
2. The decode answer crossing splits into `decodePosted` and `decodeFinished`/`decodeFailed`. Slot mint/release also appear in `models/handle_table.qnt`.
3. `CAP = 64` is a `const` bound, and `restore` and `matches` are defined.
4. Captures come from `tests/apps/assets`, Music's cover spec, Mandelbrot's pixel-binding specs, and a threaded `host/tests/` cancellation race.

*roc-star.* `tests/star/raster/correctness.roc`: `Ui.raster` accepts inputs iff `width, height in 1..8192`, `width * height <= 8_388_608`, and `rgba.len() == width * height * 4`, checking `InvalidDimensions`, `TooLarge`, and `InvalidBytes` with no `U32` overflow up to `U32.max`; `Raster.size` returns exact sides; `longest_side` clamps to `16..8192`. `tests/star/raster/perf.roc` runs `Ui.raster` on `64x64` to `2048x2048` with `max_growth: Linear` (zero-copy check).

## Tests

- `(files "tests/fixtures/photo.jpg")` feeds `decode_image`; `expect-dump` reports pixel dimensions and frame.
- `expect-probe` adds `(raster-image "label")` beside `(surface "label")` to probe pixels of decoded PNGs and Roc-built rasters.
- `tests/apps/assets` hosts specs for PNG with alpha, EXIF-rotated JPEG (verifying upright dimensions/pixels), HEIC, a text file renamed `.png` (`UnsupportedFormat`), a truncated JPEG (`DecodeFailed`), a 33 MiB slice (`TooLarge`), and holding 64 rasters then requesting a 65th (`TooManyImages`).
- `examples/starter` gets a spec dropping a song with matching cover image; `examples/mandelbrot` specs probe inside and outside the set via `(raster-image ...)`.

## Documentation

- `docs/ui.adoc`, "Builders" and new "Raster images" (reference): `raster_image`, `RasterImageProps`, `Ui.raster` (RGBA layout, `1..8192`, `8_388_608` px max), `decode_image` (`longest_side` `16..8192`, `32 MiB` slice cap, 64-image cap, errors).
- `docs/media.adoc` gains "Show a picture the user chose" (Music cover) and "Show a picture the app computed" (Mandelbrot).
- `docs/architecture-services.adoc`, "Assets" (explanation): decode queue, `HandleTable` raster lifetime, and a Mermaid slot lifecycle diagram. `docs/architecture-build.adoc`: `ImageIO` catalog entry.
- `docs/specs.adoc`, "Locators" (reference): `(raster-image "label")`.
- `docs/wire-numbers.adoc`: `SERVICE_FX` `345`, `SERVICE_CMD` `346`, `HandleKind` `86`.
- `docs/search-config.tsv`: add `raster_image`, `raster`, `decode_image`.
- Release notes: "`Ui.raster_image` shows a picture decoded from a file handle (`Ui.decode_image`) or built from the app's own pixels (`Ui.raster`)."

## Examples

Music (`examples/starter`) pairs cover images beside songs (falling back to a deterministic two-colour gradient from `logic/Cover.roc`). `examples/starter/tests/star/correctness.roc` verifies `Ui.raster` accepts any generated cover and `perf.roc` checks `16x16` to `256x256` with `max_growth: Linear`.

Mandelbrot (`examples/mandelbrot`) renders bands into RGBA bytes shown by `Ui.raster_image` behind its overlay `Ui.surface`. `examples/mandelbrot/tests/star/correctness.roc` checks 4 bytes per pixel and opaque colours; `perf.roc` checks `64` to `16_384` pixels with `max_growth: Linear`.

## Decisions

- **No separate `Grants.image_codecs`**: `Engine.File` already authorizes reading that file, packaged assets are bundled by the app, and ImageIO needs no extra macOS consent or grant, so `decode_image` and `bind_raster` use `.free` `Authority` in `ServiceTable`.
- **Use ImageIO thumbnail API rather than `NSBitmapImageRep`**: `NSBitmapImageRep` decodes full 48 MP photos (~190 MB) before scaling and ignores EXIF orientation, whereas `CGImageSourceCreateThumbnailAtIndex` downscales and rotates in one pass.
- **Show first frame of animated GIFs**: Animated image playback is left out until an example needs it.

## Performance

- **What can grow:** Pixels of an image (up to 8,192 a side), images held (up to 64) and views showing them. An update that changes no picture must send and copy no pixels.
- **Record:** The specs of `tests/apps/assets`, Music's cover spec, Mandelbrot's, the roc-star suite `tests/star/raster/perf.roc`, and a scenario in `bench/app` with images of 64, 512 and 2,048 pixels a side and with 1, 16 and 64 of them.
- **Expected cost:** Decoding is off the main thread and its answer is a token. Pixels the app builds cross once for each binding, as `width * height * 4` command bytes, and are copied into the `CGImage` on the main thread. `(expect-work (command-bytes …))` after an unrelated click shows they are not sent again.
- **Look for:** The same RGBA sent again for a second view or a re-render. Up to 32 MiB copied on the main thread in one turn. A picture decoded at full size and then scaled, or an old `CGImage` kept after a swap.
- **Queries:** `turns`, `syncs`, `effects`, `allocations`, `resources` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Raster`, `RasterProps`, `RasterError`, `Ui.raster` (`U64` overflow-safe checks), `DecodeProps`, `DecodeError`, `decode_image`, `ImageSource`, `RasterImageProps`, and `raster_image`, with `SERVICE_FX` `345`, `SERVICE_CMD` `346`, and `HandleKind` `86` recorded in `docs/wire-numbers.adoc` (`.free` `Authority`).
- [ ] `host/drawing/Images.swift` and `host/elements/RasterImageKind.swift` (registered in `ElementRegistry`, sharing `Picture` in `host/elements/Assets.swift` with `AssetImageKind.swift` and implementing `ElementKind` `dump`, `locators`, and `matches`) decode files off `@MainActor` (with 32 MiB slice cap, EXIF transform, `16..8192` scaling), copy `Ui.raster` RGBA bytes into sRGB straight-alpha `CGImage`s, release dropped `CGImage`s on unmount/swap, and catalog `ImageIO` / `CoreGraphics` symbols in `host/interfaces.json`.
- [ ] `models/raster_store.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/RasterStoreModelTests.swift` and capture validation (`blueprint run check -- models`) pass.
- [ ] `tests/star/raster/{correctness,perf}.roc`, `examples/starter` and `examples/mandelbrot` `roc-star` suites, and all specs in `tests/apps/assets`, `examples/starter`, and `examples/mandelbrot` pass (`cli/Bundle.roc` regenerated).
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
