---
title: Draw the vector pictures of an app on the picture queue
area: foundation
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [host/elements/AssetPictures.swift, host/elements/Assets.swift, host/tests/AssetPicturesTests.swift, tests/apps/assets/, docs/architecture.adoc]
---

Once this lands, a PDF or SVG file in `assets/` costs the main thread no more than a PNG does: it learns the size and draws finished pixels.

## What it costs today

`AssetPictures` decodes a file with pixels on a serial queue. A vector file has none, so the main thread opens it with `NSImage` and draws it. Opening costs little, however many commands the file has. The first draw at each size replays them all, and AppKit reuses the result while the size stays.

A symbol or a logo has a few dozen commands, and its cost doesn't show. A map or a plan that was exported from a drawing program has many thousands. The first draw then takes many times as long as a frame, and the page doesn't react meanwhile. Each step of a window's resize gives the view another size, so a window with such a picture can't be resized smoothly.

## The change

1. **The queue draws the file** into a bitmap with the pixels that the view shows, and the view draws that. `PictureDecoder.decode` already draws an `NSImage` into pixels of its own.
2. **The key holds the size in pixels** instead of a number of halvings, because a vector file has no pixels to halve. While a view changes its size, it draws the picture that it has, scaled. Only the size that it has when a decode ends is asked for next, so at most one decode for each view waits.
3. **The natural size stays with the main thread,** which asks `NSImage` for it once for each file, because the first layout needs it.
4. **`AssetPictures.Source.vector` keeps the size alone,** and `Picture.draw` has one path instead of two.

## Tests

- Host tests: a view of a PDF draws nothing on the main thread but finished pixels, a changed size asks for one more decode, and a view that changes its size many times during one decode asks for one more and not for each.
- The spec of `tests/apps/assets` expects `(picture-decode = 1)` where it shows `mark.pdf`.

## Modelling

Quint: none. The queue and its cancellation are those of pictures with pixels.

## Documentation

`docs/architecture.adoc`, "Pictures of assets": the sentence about vector files goes.

## Performance

- **What can grow:** the drawing commands of a file, and how often a view changes its size.
- **Record:** the bench `images` with a vector file of many thousand paths, at its three sizes.
- **Expected cost:** one decode for each size that is shown, and none for a redraw at the same size. The main thread copies pixels.
- **Look for:** a turn or a draw on the main thread that grows with the file.
- **Queries:** `workers` for the span `picture-decode` with the bytes of the file, and `idle_work` for the count.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The main thread replays no drawing command of an asset.
- [ ] A window with a large vector picture keeps to the target of a tick while it is resized.
- [ ] A vector picture is as sharp as before on each screen once its size stays.
