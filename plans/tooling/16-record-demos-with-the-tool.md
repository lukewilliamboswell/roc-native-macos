---
title: Record a demo with `macos.roc record`, without ffmpeg or Screen Recording
area: tooling
kind: feature
size: M
depends_on: ["Take a screenshot in a spec, and one when a spec fails", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/*/tests/specs, cli/Record.roc (new), cli/Command.roc, cli/MacOS.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/driver/Capture.swift, host/driver/Spec.swift, host/interfaces.json, scripts/record_demos.roc, scripts/src/Demo.roc, docs/tool.adoc, docs/test.adoc, docs/checking.adoc]
---

An author records their app's `(demo …)` spec as a looping GIF, or as PNG frames, with one command from a release: `roc macos.roc record tests/specs/demo.scm`. Today a demo can be written and parsed by anyone (`docs/specs.adoc`), but only a contributor can record one: `scripts/record_demos.roc` runs from a checkout, calls `screencapture -l<window>` every 100 ms (`scripts/record_demos.roc:196`) and assembles the frames with `ffmpeg` (`scripts/record_demos.roc:160-162`). It needs `ffmpeg` on `PATH` and Screen Recording permission for the terminal, which keeps it out of the check gate (`docs/checking.adoc`, "Demos").

## Proposed API

```sh
roc macos.roc record tests/specs/demo.scm               # .macos/specs/demo/demo.gif
roc macos.roc record tests/specs/demo.scm --format png  # .macos/specs/demo/frame-0001.png …
```

```roc
## Output format and width options for `record`.
Options := {
	spec : Str,
	format : [Gif, Png] ?? Gif,
	width : U32 ?? 800,
}

RecordError : [
	NotADemo(Str),
	InvalidWidth(Str),
	RecordNotAMac({ command : Str, system : Str }),
	NoFramesCaptured(Str),
]
```

`record` takes one spec path, which must parse as a `(demo …)`; a `(test …)` is refused in one sentence pointing to `test` (`NotADemo`). `--format` accepts `gif` (default) or `png`; `--width` accepts `16..3840` pixels (default `800`), rejecting `0` or out-of-range values at parse time (`InvalidWidth`). It builds the app for this Mac as `test` does, runs the demo with real waits, and prints the written file path, byte size, frame count, and duration in milliseconds. It runs only on a Mac (`RecordNotAMac` elsewhere).

The command and its formats follow the Windows tool (`roc-native-windows/docs/spec-runner.adoc`), with the host performing the frame capture on both platforms.

## Host work

- Setup lines in `ROC_SPEC` (`0\tout\t<dir>` from `tooling/15` plus `0\trecord\t<gif|png>\t<width>`) drive recording with no new environment variable (`scripts/src/Spec.roc` and `scripts/src/SpecRun.roc` kept byte-identical to `cli/`).
- Every 100 ms on a `@MainActor` timer from the first step to `@done` (bounded at a 120-second / 1,200-frame safety cap so hung demos fail cleanly instead of growing unboundedly), the host captures the content view using `Capture.swift` (`tooling/15`), scales it proportionally to `width` pixels with Core Graphics, and compares raw pixel bytes with the prior frame. Identical consecutive frames are dropped, adding their elapsed milliseconds to the previous frame's delay (`min 10 ms` GIF tick floor).
- Under `png`, frames are written incrementally as `frame-0001.png`, ... beside `frames.txt` (one line per frame: `frame-0001.png\t<ms>`).
- Under `gif`, once `@done` arrives, the host encodes the GIF once on a background queue: `CGImageDestinationCreateWithURL` (`com.compuserve.gif`, frame count), `CGImageDestinationSetProperties` (`kCGImagePropertyGIFLoopCount: 0`), `CGImageDestinationAddImage` per frame (`kCGImagePropertyGIFDelayTime`), and `CGImageDestinationFinalize`. `@MainActor` calls `NSApp.terminate(nil)` only in the completion callback after `CGImageDestinationFinalize` succeeds (printing a one-line error and exiting non-zero if finalize fails or zero frames were captured). Roc is never called from that background queue.
- ImageIO symbols added to `host/interfaces.json` under `/System/Library/Frameworks/ImageIO.framework`, each citing Apple's ImageIO documentation per `host/PROVENANCE.md`: `_CGImageDestinationCreateWithURL`, `_CGImageDestinationSetProperties`, `_CGImageDestinationAddImage`, `_CGImageDestinationFinalize`, `_kCGImagePropertyGIFDictionary`, `_kCGImagePropertyGIFLoopCount`, `_kCGImagePropertyGIFDelayTime`.

## Tool work

`cli/Record.roc` clears `.macos/specs/<stem>/`, plans the run, validates `(demo ...)`, and prints the summary. `Spec.lower_with` emits the output dir and recording setup lines. `scripts/record_demos.roc` drops `screencapture` in favor of host PNG frames (keeping the loopback fixture HTTP server for Releases' demo and the 400 KB README tile limit).

## Modelling

Quint: none. Recording has one ordering rule (the app terminates only after `CGImageDestinationFinalize` completes), covered directly by a host unit test and integration check.

roc-star: `tests/star/tool/correctness.roc` tests `Record.parse_frames_txt` and `Record.summarize`: any valid or malformed `frames.txt` is parsed or refused with a typed error without crashing, durations `<= 0` or overflow sums are rejected, and the reported total length equals the sum of frame durations.

## Tests

Counter's demo is recorded in the `examples` stage as PNG frames, checking `frames.txt` has `>= 2` frames whose duration sum matches the demo's waits within 20%. A second run records a GIF and checks its `GIF89a` header, frame count, and complete file on disk immediately upon process exit. `cli/Command.roc` / `cli/Record.roc` `expect`s cover `--format`, `--width` bounds (`0`, `4000`, `800`), non-Mac error, and rejecting `(test …)`. Runs cleanly on headless CI runners without Screen Recording permission.

## Documentation

- `docs/tool.adoc`, "Commands" (reference): `record` row with `--format` and `--width`.
- `docs/test.adoc` (how-to): add "Record a demo" against Music's `tests/specs/demo.scm` (writing `(demo …)`, running `record`, formats, output paths, 100 ms interval).
- `docs/checking.adoc`, "Demos" (how-to): update `scripts/record_demos.roc` steps to use host PNG frames and optional `ffmpeg` palette compression for README tiles.
- Release notes: "`macos.roc record SPEC` records a `(demo …)` spec as a GIF or PNG frames."

## Examples

All nine apps have a `(demo ...)` spec recorded this way for the `README.md` grid. Music (`examples/starter`) ships `tests/specs/demo.scm` playing a song and switching a preset, with comments explaining pacing. Releases (`examples/releases`) records against the script's loopback HTTP fixture server with no network access.

## Decisions

- **Use ImageIO for `record` and keep `ffmpeg` optional in `scripts/record_demos.roc`**: Authors get zero-dependency GIF output from `macos.roc record` via ImageIO; `scripts/record_demos.roc` captures PNG frames via the host and keeps `ffmpeg` palette quantization only for squeezing README tiles under 400 KB.
- **Record content view only**: Match `Capture.swift` (`tooling/15`) and refresh the README tiles once rather than reaching into private AppKit window-frame views.
- **Support both `Gif` and `Png` formats**: Keep GIF as the default for direct sharing while keeping PNG frames + `frames.txt` for downstream tooling and README tile optimization.

## Acceptance Criteria

- [ ] `cli/Record.roc` / `cli/Command.roc` support `record SPEC [--format gif|png] [--width N]`, reject `(test ...)` specs, reject non-Mac hosts and out-of-range widths (`< 16` or `> 3840`) with one-sentence `Command.explain` errors, and clear `.macos/specs/<stem>/` before each run.
- [ ] `host/driver/Capture.swift` and `Spec.swift` capture frames every 100 ms (capped at 120 s / 1,200 frames), deduplicate identical frames, scale proportionally, finalize ImageIO GIFs on a background queue before `NSApp.terminate`, and add the 7 reviewed ImageIO symbols to `host/interfaces.json`.
- [ ] `tests/star/tool/correctness.roc`, `Record` `expect`s, Counter PNG/GIF recording tests in `examples`, and `blueprint run check` pass without Screen Recording permission.
- [ ] `docs/tool.adoc`, `docs/test.adoc`, and `docs/checking.adoc` are updated.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Capture a screenshot or record a demo"
- `roc-native-windows/docs/contributing.adoc`, "Refresh the README recordings"
- https://developer.apple.com/documentation/imageio/cgimagedestination
- https://developer.apple.com/documentation/imageio/cgimagedestinationcreatewithurl(_:_:_:_:)
- https://developer.apple.com/documentation/imageio/kcgimagepropertygifdelaytime
