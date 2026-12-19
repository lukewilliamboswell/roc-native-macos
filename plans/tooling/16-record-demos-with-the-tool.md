---
title: Record a demo with `macos.roc record`, without ffmpeg or Screen Recording
area: tooling
kind: feature
size: M
depends_on: ["Take a screenshot in a spec, and one when a spec fails", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/*/tests/specs, cli/Record.roc (new), cli/MacOS.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, host/Capture.swift, host/Spec.swift, host/interfaces.json, scripts/record_demos.roc, scripts/src/Demo.roc, docs/tool.adoc, docs/test.adoc, docs/contributing.adoc]
---

An author records their app's `(demo …)` spec as a looping GIF, or as PNG frames, with one command from a release: `roc macos.roc record tests/specs/demo.scm`. Today a demo can be written and parsed by anyone (`docs/apps.adoc:567-571`), but only a contributor can record one: `scripts/record_demos.roc` runs from a checkout, calls `screencapture -l<window>` every 100 ms (`scripts/record_demos.roc:196`) and assembles the frames with ffmpeg (`scripts/record_demos.roc:160-162`). It needs ffmpeg on PATH and the Screen Recording permission for the terminal, which is why it is outside the check gate (`docs/contributing.adoc:386-388`).

## Proposed API

```sh
roc macos.roc record tests/specs/demo.scm               # .macos/specs/demo/demo.gif
roc macos.roc record tests/specs/demo.scm --format png  # .macos/specs/demo/frame-0001.png …
```

```roc
## What `record` writes.
Format : [Gif, Png]
```

`record` takes one spec, which must be a `(demo …)`; a `(test …)` is refused with a sentence that points at `test`. It builds the app for this Mac as `test` does, runs the demo with its real waits, and prints the file it wrote with its size, frame count and length. It runs only on a Mac.

The command and its formats are the Windows tool's (`roc-native-windows/docs/spec-runner.adoc:829-842`). The host does the capturing on both platforms.

## Host work

- With the setup line `0<TAB>record<TAB>gif` or `png` in `ROC_SPEC`, which the tool writes and which adds no variable, the host takes a frame of the window every 100 ms on a main-thread timer from the first step to `@done`, with the capture the screenshot issue adds. A frame whose pixels equal the previous frame's is dropped and its time added to the one before, which is what the script's ffmpeg filter does today.
- PNG frames are written as they are taken, with a `frames.txt` of each frame's name and duration in milliseconds.
- A GIF is written once, after the last step, on a background queue: `CGImageDestinationCreateWithURL` with the type `com.compuserve.gif` and the frame count, `CGImageDestinationSetProperties` for the loop count, `CGImageDestinationAddImage` for each frame with its delay, then `CGImageDestinationFinalize`. The app exits when the file is closed. Roc is not called from that queue.
- ImageIO is new to the catalog: the four functions above and the constants `kCGImagePropertyGIFDictionary`, `kCGImagePropertyGIFLoopCount` and `kCGImagePropertyGIFDelayTime` join `host/interfaces.json` under `/System/Library/Frameworks/ImageIO.framework`, by Apple's documentation of each.
- Frames are scaled to a width the tool passes, 800 pixels by default, with Core Graphics, which is linked already.

## Tool work

`cli/Record.roc` plans the run and names the outputs; `Spec.lower` gains the run's options (the output directory, the failure picture and the recording format) and writes them as setup lines. `scripts/record_demos.roc` keeps choosing the apps, running the fixture HTTP server that the Releases demo reads from, and enforcing the 400 KB tile limit, and asks the host for PNG frames in place of `screencapture`. Whether it still needs ffmpeg is the first open question.

## Modelling

Quint: none. Recording has one ordering rule, that the app exits only after the file is closed, and it is one completion handler with a test of its own below.

roc-star: `tests/star/tool/correctness.roc` gains a target for `Record`'s reading of `frames.txt`: any text is read or refused without a crash, and the length the tool prints is the sum of the frame durations.

## Tests

Counter's demo is recorded in the `examples` stage as PNG frames, and the stage checks the frame list: at least two frames, durations summing to within 20% of the demo's waits. A GIF is written once and checked for its signature, its frame count, and that the file is complete when the app has exited. `cli/MacOS.roc` `expect`s cover the command line and the refusal of a `(test …)`. No Screen Recording permission is needed, so this runs on the CI runner.

## Documentation

- `docs/tool.adoc`: a `record` row in "Commands" (reference). `docs/test.adoc`: a how-to, "Record a demo", written against Music's `tests/specs/demo.scm`: writing a `(demo …)`, the one command that records it, the two formats, where files go, and the frame interval.
- `docs/contributing.adoc`, "Demos": the script's new steps, and that only the README's palette pass still needs ffmpeg, if it does.
- Release notes: "`macos.roc record SPEC` records a `(demo …)` spec as a GIF or PNG frames."

## Examples

All nine apps: each app's demo is recorded this way, and the tile in the repository's `README.md` is that recording. Music (`examples/starter`) ships a `tests/specs/demo.scm` that plays a song and switches a preset, with comments that say what each step shows and how to pace a demo of the reader's own. The Releases demo (`examples/releases`) reads from the fixture HTTP server the script runs, so it records without the network.

## Open questions

- GIF size. ffmpeg builds one palette for the whole recording, and the README's tiles are held under 400 KB that way (`docs/contributing.adoc:381-383`). ImageIO chooses colours a frame at a time, and I have not measured what it writes for these demos. I'd ship `record` with ImageIO for authors, keep ffmpeg in `scripts/record_demos.roc` over the host's PNG frames for the README, and drop ffmpeg there only if ImageIO's tiles fit.
- The title bar, which today's tiles show and a content-view capture does not. I'd record content only and redo the README tiles once.
- Whether to skip the GIF and ImageIO altogether and ship PNG frames only. I'd keep the GIF: a README tile is what a demo is for.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Capture a screenshot or record a demo"
- `roc-native-windows/docs/contributing.adoc`, "Refresh the README recordings"
- https://developer.apple.com/documentation/imageio/cgimagedestination
- https://developer.apple.com/documentation/imageio/cgimagedestinationcreatewithurl(_:_:_:_:)
- https://developer.apple.com/documentation/imageio/kcgimagepropertygifdelaytime
