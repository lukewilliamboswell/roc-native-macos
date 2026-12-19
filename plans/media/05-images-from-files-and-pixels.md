---
title: Show an image from a file handle or from the app's own pixels
area: media
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give the host's handle table a kind for each resource", "Move about, gallery, player and visualizer to tests/apps as fixtures", "Replace workers with Mandelbrot, a fractal explorer", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/main.roc, host/Assets.swift, host/Images.swift, host/Views.swift, host/Files.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, host/tests/, models/raster_store.qnt, tests/star/raster/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/specs.adoc, docs/wire-numbers.adoc, tests/apps/assets, examples/starter, examples/mandelbrot, cli/Bundle.roc]
---

An app can preview a photo the user picked or dropped, and draw pixels it computed itself, such as a heatmap or a thumbnail. Today the only picture an app can show is a file it ships: `Ui.asset_image` takes a name inside `assets/` (`platform/Ui.roc:666-671`), the host reads it with `NSImage(contentsOfFile:)` and keeps it for the process's life (`host/Assets.swift:68-77`), and a name that isn't there stops the app. A `File` handle can be read, digested and saved, but no view shows one.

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

## `InvalidBytes`: `rgba` is not exactly `width * height * 4` bytes.
RasterError : [InvalidDimensions, InvalidBytes, TooLarge]

## Check the app's pixels and wrap them. Pure: nothing reaches the host
## until a view shows the raster.
raster : RasterProps -> Try(Raster, RasterError)

## How a file is decoded. The picture is scaled down, keeping its shape,
## until its longer side is at most `longest_side` pixels (16 to 8,192).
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

`Raster`, `raster`, `decode_image` and `ImageSource` are Windows' names (`platform/Ui.roc:2380-2438` there). Four things differ:

- The view is `raster_image`, because `Ui.image` is already the SF Symbol builder here (`platform/Ui.roc:631`).
- `decode_image` takes `longest_side`. ImageIO can decode straight to a smaller size without ever holding the full picture, so a 48-megapixel photo is not `TooLarge` here as it is under Windows' 8,388,608-pixel limit; the limit applies only to pixels the app builds.
- The errors are two types. `raster` is pure and can fail in three ways; a decode fails in others, and one union would make each caller match cases that can't happen.
- Windows' `Unavailable`, `TimedOut` and `Refused` are gone. ImageIO is always there, a decode a `watch_latest` has moved on from is dropped, and the one admission limit has its own tag.

## Host work

*The view.* `ui-raster-image` is the `Picture` view `ui-asset-image` already uses (`host/Assets.swift:104-170`, made at `host/Views.swift:255`), given a `CGImage` in place of an asset name. Its natural size is the raster's size in points at one pixel a point, `interpolation` sets the context's interpolation quality before it draws, and a dump prints its pixel size and frame as an asset image's does.

*Decoding.* `decode_image` is a service request of the platform's own, answered once with the raster's token in the answer's handle list. On the main thread the host resolves the file token to its `FileEntry`, then decodes on the file jobs' queue (`host/Files.swift`): `CGImageSourceCreateWithURL`, then `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform` and `kCGImageSourceThumbnailMaxPixelSize`. A file ImageIO has no reader for is `UnsupportedFormat`; one it starts and can't finish is `DecodeFailed`; one that went away is `Unreadable`. A slice of a file is read into memory first, up to 32 MiB, and is `TooLarge` past that. The answer hops back with `DispatchQueue.main.async` and enters Roc only if its request is still tracked, the rule every effect follows (`docs/architecture.adoc`, "Effects and threads").

*Handles.* A decoded raster is a host handle: the engine's `HostHandle` over a kind of its own in the page's handle table ("Give the host's handle table a kind for each resource"), capped at 64, retired through `roc_dealloc` as file handles are (`docs/architecture.adoc`, "Files", Release). Showing one sends its token. A raster made by `Ui.raster` holds its bytes in Roc; when a view first shows it, the builder sends them once in a service command bound to that view, as Windows' `with_raster_binding` does (`platform/Ui.roc:2581` there), and the host copies them into a `CGImage` (`CGImageCreate` over a data provider, sRGB, non-premultiplied alpha last).

*Formats.* What ImageIO reads. The manual names PNG, JPEG, HEIC, TIFF, GIF (its first frame), BMP and WebP, and the specs cover PNG, JPEG and HEIC. Windows decodes PNG, JPEG and BMP.

*The catalog.* ImageIO is a new library in `host/interfaces.json` (`/System/Library/Frameworks/ImageIO.framework/Versions/A/ImageIO`), with the `CGImageSource` functions and option constants above. CoreGraphics, already there, gains `CGImageCreate`, the data-provider constructor and the sRGB colour space name if the audit names them. The evidence for each is its page on developer.apple.com, listed under References.

## Modelling

*Quint.* `models/raster_store.qnt` models the raster table against Roc's references, the views and the decode queue. Its state is each slot (free, held) with its generation, whether Roc still holds its handle, the views showing it, the decode requests (in flight, posted, cancelled) and the answers the file queue has posted that the main thread has not yet run. The actions carry the host's names: `decodeRequested`, `decodePosted`, `decodeFinished`, `decodeFailed`, `cancelRequest`, `rocReleased`, `showRaster`, `hideRaster`, `unmountView` and `bindPixels`. The invariants:

- a slot is freed exactly once, and only when Roc has released it and no view shows it;
- a view never draws a freed slot, and a token from an earlier generation of a slot resolves to nothing;
- a decode whose request was cancelled leaves no slot held;
- never more than 64 slots are held, and the next decode answers `TooManyImages`;
- an answer enters Roc only for a request that is still tracked.

Witness runs to keep: Roc releasing a raster a view still shows, a decode finishing after its site was disposed, the sixty-fifth decode, and a slot reused while an old token is still in a batch. `host/tests/RasterStoreModelTests.swift` replays the traces the model generates against the real table with a stub decoder, restates each witness as a case of the same name, and runs a seeded walk.

A decode runs on the file jobs' queue, so the model is also validated from real runs:

1. The main thread records `decodeRequested`, `cancelRequest`, `decodeFinished`, `decodeFailed`, `rocReleased`, `showRaster`, `hideRaster`, `unmountView` and `bindPixels`. The file jobs' queue records `decodePosted` when ImageIO has answered. The arguments are the request's number, the slot's index and generation, a view's number, and a Bool for a decode that produced a picture.
2. A decode's answer is the one crossing. It is split into `decodePosted`, recorded on the queue before the hop, and `decodeFinished` or `decodeFailed`, recorded on the main thread when the hop runs. The queue may wait under `lossless`. A decoded raster is a handle of the page's table, so `rocReleased` is recorded on the main thread, where the page's Roc frees it; the same slot's mint and release also appear in the page's trace of `models/handle_table.qnt`.
3. The rules take the cap of 64 as a constant, and the model defines `restore` and `matches`.
4. Captures come from the decode specs of the assets fixture, `tests/apps/assets`, from Music's cover spec and from Mandelbrot's specs, which bind pixels at every band. A threaded case in `host/tests/` cancels requests while their decodes post.

*roc-star.* `tests/star/raster/correctness.roc`, over the staged platform: `Ui.raster` accepts a record exactly when each side is 1 to 8,192, the pixels number at most 8,388,608 and the bytes number four a pixel, and names the right error otherwise, with no overflow for sides up to the largest `U32`; `Raster.size` returns the sides given; a `longest_side` outside 16 to 8,192 is held to that range. `tests/star/raster/perf.roc` calls `Ui.raster` on 64 × 64 to 2,048 × 2,048 pixels; the ceiling is `Linear` and the cost should be flat, since it checks a length and copies nothing.

## Tests

No spec needs a camera or a network: every picture is a fixture file or bytes built in Roc.

- The existing `(files "tests/fixtures/photo.jpg")` step gives the file. `expect-dump` shows the raster image's pixels and frame.
- `expect-probe` learns a `(raster-image "label")` locator beside `(surface "label")`, so a spec reads a pixel of a decoded PNG and of a four-pixel raster built in Roc.
- These probes need a contrived screen, so they are specs of a screen this issue adds to the fixture app `tests/apps/assets`, which "Move about, gallery, player and visualizer to tests/apps as fixtures" creates.
- Music gets one spec that drops a song with its picture and expects the cover in the dump. Mandelbrot's existing specs probe a pixel inside the set and one outside it, through the new locator.
- Fixtures: a small PNG with alpha, a JPEG with an EXIF rotation (to prove it comes out upright), a HEIC, a text file renamed `.png` (`UnsupportedFormat`), and a truncated JPEG (`DecodeFailed`).

## Documentation

- `docs/ui.adoc`, "Builders" (reference): rows for `raster_image` and its props. A new "Raster images" section after "Drawing" (reference): `Ui.raster` and its byte layout, `decode_image` and its formats, the 2,048-pixel default, the limits (8,192 a side, 8,388,608 pixels, 32 MiB a slice, 64 images held) and each error.
- `docs/media.adoc` gains two how-tos. "Show a picture the user chose" decodes a dropped file and shows it, with Music's cover as its code. "Show a picture the app computed" fills a raster from bytes, with Mandelbrot's picture as its code. Each links to the reference.
- `docs/architecture-services.adoc`, "Assets" (explanation): the decode path, the raster table and when a slot is freed, with a Mermaid state diagram of a slot from its mint to its release that shows who holds it at each step. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files": ImageIO joins the list of libraries.
- `docs/specs.adoc`, "Locators" (reference): the `(raster-image "label")` locator.
- `docs/wire-numbers.adoc`, "Service kinds" and "Handle kind numbers" (reference): the decode request, the command that binds pixels to a view, and the raster's handle kind.
- Release notes: "`Ui.raster_image` shows a picture decoded from a file handle (`Ui.decode_image`) or built from the app's own pixels (`Ui.raster`)."

## Examples

Two apps are the home, one for each way a raster is made.

Music (`examples/starter`) shows covers, where today it shows no artwork. A picture dropped with a song and named like it (`song.jpg` beside `song.mp3`) becomes that song's cover, paired by name as its lyrics already are, and shown in the player panel and the queue. A song with no picture gets a generated cover: a two-colour gradient computed in Roc from the song's name, so each song keeps its own look. Music's `logic/` package gains the image extensions in `Pairing` and a `Cover` module that computes the placeholder's pixels. `examples/starter/tests/star/correctness.roc` checks that a cover of any name is accepted by `Ui.raster`, that the same name always gives the same pixels, and that a picture pairs with exactly the song its lyrics would. `perf.roc` computes covers of 16 × 16 to 256 × 256 with `max_growth: Linear` in the pixels.

Mandelbrot (`examples/mandelbrot`) moves its picture from filled rectangles to pixels, in one change. Each band job answers its rows as RGBA bytes, the page copies them into the picture's bytes, and one `Ui.raster_image` shows the result at one pixel a point. The image is the background of a `Ui.overlay` and the surface stays in front of it for what the app draws over the picture. `Runs`, which packed a row into rectangles, goes from its `logic/` package, and `Palette` gains the bytes of a colour. `examples/mandelbrot/tests/star/correctness.roc` checks that a band's bytes number four a pixel for any size and that every count maps to an opaque colour; its `perf.roc` colours bands of 64 to 16,384 pixels with `max_growth: Linear`.

What a reader learns from the new code: Music shows that a decode is a request with errors a person can be told about, and that a handle held in a signal keeps its picture alive. Mandelbrot shows how to lay out RGBA bytes, why the work of colouring stays in the jobs, and what it costs to send a picture's bytes again when one band changes. The comments in each say what to change for another source of pixels.

Contrived cases stay out of both apps: the renamed text file, the truncated JPEG, the EXIF rotation and the sixty-fifth image are specs of `tests/apps/assets`. Neither README gains a section; the two how-tos in the manual are the walkthroughs.

## Open questions

- Does decoding need a grant? Windows has `Grants.image_codecs`, which there also gates `asset_image`. Recommendation: none on macOS. A `File` is already the authority to read that file, the decoder is a system framework every AppKit app loads, and `asset_image` works without one today. This is the security area's call.
- Should `NSBitmapImageRep` do the decoding, to keep ImageIO out of the catalog? Recommendation: no. It decodes at full size, so a 48-megapixel photo costs about 190 MB before it is scaled down, and ImageIO's thumbnail path rotates by the EXIF orientation in the same call.
- Animated GIFs show their first frame. Recommendation: leave animation out until someone needs it.

## References

- Windows precedent: `docs/ui.adoc` ("Raster images"), `platform/Ui.roc` (`Raster`, `raster`, `decode_image`, `image`), `host/src/raster.rs`, `host/src/effects/images.rs` in roc-native-windows.
- https://developer.apple.com/documentation/imageio/cgimagesourcecreatewithurl(_:_:)
- https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)
- https://developer.apple.com/documentation/imageio/kcgimagesourcethumbnailmaxpixelsize
- https://developer.apple.com/documentation/imageio/kcgimagesourcecreatethumbnailwithtransform
- https://developer.apple.com/documentation/coregraphics/cgimage/init(width:height:bitspercomponent:bitsperpixel:bytesperrow:space:bitmapinfo:provider:decode:shouldinterpolate:intent:)
