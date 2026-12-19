---
title: Take a screenshot in a spec, and one when a spec fails
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/*/tests/specs, examples/*/README.md, tests/apps/surface, host/Spec.swift, host/Capture.swift (new), host/Drawing.swift, host/SurfaceShaders.swift, cli/Spec.roc, cli/SpecRun.roc, cli/Cases.roc, cli/MacOS.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/specs.adoc, docs/test.adoc, docs/tool.adoc, docs/contributing.adoc]
---

A spec writes a PNG of the window at any step with `(screenshot "after-add")`, and `roc macos.roc test --screenshot-on-failure` leaves a picture of the window as it stood when a step failed. The app draws the picture itself, so it needs no Screen Recording permission, no focus and no other program, and it works on a CI runner. Today a spec can only print the window's number with `(window)` (`host/Spec.swift:297-298`) for someone to run `screencapture -l<number>` by hand, which is how the manual says to check both appearances (`docs/contributing.adoc:686-687`). A failed spec reports text alone: the mismatch and the last twelve lines of standard error (`cli/SpecRun.roc:111-117`).

## Proposed API

```scheme
(test "add a todo"
  (steps
    (fill (text-field) "Buy milk")
    (submit (text-field))
    (screenshot "after-add")))
```

```sh
roc macos.roc test --screenshot-on-failure
```

`(screenshot "name")` writes `.macos/specs/<spec>/<name>.png`, and the tool prints the path. A name holds letters, digits, `-` and `_`, and a name used twice in one spec is a parse error. With `--screenshot-on-failure`, a step the host cannot take, or the last step of a spec the tool judges failed, leaves `.macos/specs/<spec>/failure.png`, and the `FAIL` report names it.

A screenshot is a record for a person to look at. It is never compared: a dump or a probe is the check (`docs/specs.adoc`, "Dumps"), since pixels change with the system's fonts and macOS release. Windows has the same step, the same flag and the same rule (`roc-native-windows/docs/spec-runner.adoc:818-827`). Its `(screenshot (window "Title") "name")` form waits for this platform to have more than one window.

## Host work

A new `host/Capture.swift`, main thread only, used only under `ROC_SPEC`.

- The picture is the window's content view, drawn with `NSView.bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)` after a `layoutSubtreeIfNeeded()`, then encoded with `NSBitmapImageRep.representation(using: .png, properties: [:])`, as `ROC_SURFACE_SHOTS` already encodes a surface's frame (`host/SurfaceShaders.swift:565`). The title bar is not in it.
- `cacheDisplay` draws views. It does not see a layer whose contents were set directly, and two kinds of drawing surface do that: one with a trail shows its history bitmap as `layer.contents` (`host/Drawing.swift:997-1008`), and a Metal surface presents through its own layer. So after the views are drawn, the capture draws each drawing surface's latest frame over that surface's rectangle, from the `CGImage` the surface already keeps (`host/Drawing.swift:501`) or the Metal texture `ROC_SURFACE_SHOTS` reads back.
- Pixels are at the window's backing scale. A spec's window is on a virtual screen (`host/Spec.swift:16-18`), so the size in points is the same on every Mac, and the pixel size differs between a 1× and a 2× display.
- The directory comes from a setup line in `ROC_SPEC`, the variable that already carries a run's steps and setup (`cli/Spec.roc:188-196`, `host/Spec.swift:97-117`): the tool writes `0<TAB>out<TAB><dir>` at the head of every run. No variable is new. A `screenshot` step in a run without that line is a fatal error that says so. A file that cannot be written fails the step with the system's message.
- The failure picture is taken in the two places a run ends early: the `.failed` case of `Host.run(spec:)` (`host/Spec.swift:151-158`) and the 30-second `await-work` timeout (`host/Spec.swift:142-144`). A spec the tool judges failed after it ran to the end has its last frame taken at `@done`, when the run's setup holds the line `0<TAB>failure-shot`, which `--screenshot-on-failure` adds.

No new system symbol is expected: `NSBitmapImageRep` and its PNG encoding are linked today. The build's audit says so if `cacheDisplay` pulls one in, and it then joins `host/interfaces.json` under AppKit.

## Modelling

Quint: none. A capture is one synchronous call on the main thread between two steps, and nothing interleaves with it.

roc-star: `tests/star/spec/correctness.roc` gains a target for screenshot names. Any name the parser accepts is one safe path component, with no `/` and no `..`, and a spec that uses a name twice is refused.

## Tests

One spec of Music (`examples/starter`) takes a screenshot, and the `examples` stage checks that the file exists, starts with the PNG signature and has the window's size in points times the backing scale. The fixture `tests/apps/surface`, which takes over the visualizer's cases, gets one under `(renderer cg)` with a trail and one under `(require-metal) (renderer metal)`, each followed by an `expect-probe` of the same point, and a check that the PNG's pixel there is not transparent. A spec that fails on purpose, run with `--screenshot-on-failure` by the consumer test, must leave `failure.png`.

## Documentation

- `docs/specs.adoc`: the `screenshot` row in "Steps" (reference); `docs/test.adoc`: a short how-to, "Take a screenshot", saying where files go, that the title bar is not in them, that pixel size follows the display's scale, and that a screenshot is never compared; `docs/tool.adoc`, "Commands": the flag in the `test` row.
- `docs/contributing.adoc`, "Add a look" (today "Styling"): the `screencapture` instruction (`docs/contributing.adoc:686-687` today) becomes a `(screenshot)` step run in both appearances.
- Release notes: "`(screenshot "name")` in a spec, and `test --screenshot-on-failure`."

## Examples

All nine apps. The picture in each app's `README.md` comes from a `(screenshot …)` step in one of its own specs, so a test run refreshes it; Music (`examples/starter`) is first. `docs/contributing.adoc` says how the pictures are refreshed, and a README says nothing about it. No app's code changes. The drawing-surface cases are in the fixture `tests/apps/surface`.

## Open questions

- The title bar. `screencapture -l` includes it and the README's tiles show it. `cacheDisplay` on the content view's superview would draw it, but that view's class is AppKit's own. I'd ship content only and decide the title bar with the recording command.
- Whether `--update` should refresh screenshots kept beside the specs. I'd keep them out of version control: `.macos/` is ignored, and a committed picture nobody compares goes stale.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Capture a screenshot or record a demo" and "Runner boundary"
- https://developer.apple.com/documentation/appkit/nsview/cachedisplay(in:to:)
- https://developer.apple.com/documentation/appkit/nsview/bitmapimagerepforcachingdisplay(in:)
- https://developer.apple.com/documentation/appkit/nsbitmapimagerep/representation(using:properties:)
