---
title: Take a screenshot in a spec, and one when a spec fails
area: tooling
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/*/tests/specs, examples/*/README.md, tests/apps/surface, host/driver/Spec.swift, host/driver/Capture.swift (new), host/drawing/Drawing.swift, host/drawing/SurfaceShaders.swift, host/drawing/SurfaceMetal.swift, cli/Spec.roc, cli/SpecRun.roc, cli/Cases.roc, cli/MacOS.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/specs.adoc, docs/test.adoc, docs/tool.adoc, docs/extending.adoc]
---

A spec writes a PNG of the window at any step with `(screenshot "after-add")`, and `roc macos.roc test --screenshot-on-failure` leaves a picture of the window as it stood when a step failed. The app draws the picture itself, so it needs no Screen Recording permission, no focus and no other program, and it works on a CI runner. Today a spec can only print the window's number with `(window)` (`host/driver/Spec.swift`) for someone to run `screencapture -l<number>` by hand, which is how the manual checks both appearances (`docs/extending.adoc`, "Add a look"). A failed spec reports text alone: the mismatch and the last twelve lines of standard error (`cli/SpecRun.roc:111-117`).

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

```roc
## Validated screenshot name: 1 to 64 ASCII letters, digits, '-' or '_', never "failure".
ShotName :: Str.{
	from_str : Str -> Try(ShotName, [EmptyName, ReservedName, BadShotChar(U8), TooLong])
	from_quote : Str -> Try(ShotName, [BadQuotedBytes(Str)])
	to_inspect : ShotName -> Str
	is_eq : _
}

## Failure screenshot mode for `test` and `SpecRun.Run`.
FailureShot : [NoFailureShot, SaveFailureShot]
```

`(screenshot "name")` writes `.macos/specs/<spec>/<name>.png`, and the tool prints the path. A valid name holds 1 to 64 bytes of ASCII letters, digits, `-`, and `_`, never `"failure"` (reserved for `--screenshot-on-failure`), and a name used twice in one spec is a parse error. With `--screenshot-on-failure`, a step the host cannot take, or the last step of a spec the tool judges failed, leaves `.macos/specs/<spec>/failure.png`, and the `FAIL` report names it. `Cases` clears `.macos/specs/<spec>/` before each spec run so stale images from earlier runs never linger.

A screenshot is a record for a person to look at. It is never compared automatically: a dump or a probe is the check (`docs/specs.adoc`, "Dumps"), since pixels change with system fonts and macOS releases. Windows has the same step, flag, and rule (`roc-native-windows/docs/spec-runner.adoc`); `(screenshot (window "Title") "name")` waits for multi-window support.

## Host work

A new `host/driver/Capture.swift`, `@MainActor` only, active only under `ROC_SPEC`:

- The picture is the window's content view, drawn with `NSView.bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)` after `layoutSubtreeIfNeeded()`, then encoded with `NSBitmapImageRep.representation(using: .png, properties: [:])`, as `ROC_SURFACE_SHOTS` already encodes a surface's frame (`host/drawing/SurfaceShaders.swift:565`). A zero-sized content view fails the step cleanly with `@k fail cannot capture zero-sized window`.
- `cacheDisplay` draws views but skips layers whose `contents` were set directly: drawing surfaces with trails (`layer.contents`, `host/drawing/Drawing.swift:997-1008`) and Metal surfaces (`host/drawing/SurfaceMetal.swift`). After `cacheDisplay`, `Capture.swift` composites each visible drawing surface's latest frame over its rectangle in the bitmap from the surface's `CGImage` (`host/drawing/Drawing.swift:501`) or Metal texture readback.
- Pixels are at the window's backing scale. A spec's window is on a virtual screen (`host/driver/Spec.swift`), so point size matches across Macs while pixel size tracks 1x vs 2x displays.
- The output directory comes from a setup line in `ROC_SPEC`: `cli/Spec.roc` (`Spec.lower_with`) writes `0\tout\t<dir>` (with path escaping) at the head of every run, and `0\tfailure-shot` when `--screenshot-on-failure` is active (`scripts/src/Spec.roc` and `scripts/src/SpecRun.roc` kept byte-identical to `cli/`). A `(screenshot ...)` step in a run without `0\tout` fails with `@k fail screenshot requires an output directory`. If creating `.macos/specs/<spec>/` or writing the PNG fails, `(screenshot ...)` fails the step with the system's error message; for `--screenshot-on-failure`, write errors print a warning on stderr and preserve the original failure report.
- Failure capture runs in the two places a run ends early: `.failed` in `Host.run(spec:)` (`host/driver/Spec.swift`) and the 30-second `await-work` timeout. When `0\tfailure-shot` is present in `ROC_SPEC`, the host also writes `failure.png` when reaching `@done`; `SpecRun` deletes `failure.png` if `Spec.judge` passes so `failure.png` remains on disk only when `Failed(...)` is returned.

No new system symbol is expected: `NSBitmapImageRep` and PNG encoding are already linked. If `cacheDisplay` pulls in an AppKit selector or symbol, it joins `host/interfaces.json` under AppKit with its Apple documentation reference.

## Modelling

Quint: none. A capture is one synchronous `@MainActor` call between two steps, with nothing interleaving.

roc-star: `tests/star/spec/correctness.roc` gains a target for `ShotName` and duplicate screenshot names. Any name accepted by `ShotName.from_str` or `ShotName.from_quote` is 1 to 64 safe path bytes (`[A-Za-z0-9_-]`, not `"failure"`, no `/`, `\`, `..`, or NUL), `to_inspect` formats a concise summary, and a spec naming the same shot twice is refused at parse time.

## Tests

`cli/Spec.roc` `expect`s cover valid/invalid `ShotName`s via `from_str` and `from_quote` (empty, `"failure"`, `"../x"`, `"a/b"`, >64 bytes, duplicate names) and `ShotName.to_inspect`. One spec of Music (`examples/starter`) takes a screenshot, and the `examples` stage checks that the PNG exists, starts with the 8-byte PNG signature, and has dimensions equal to window points times backing scale. The fixture `tests/apps/surface` runs one shot under `(renderer cg)` with a trail and one under `(require-metal) (renderer metal)`, each followed by `expect-probe` at the same point, checking that the PNG pixel there is non-transparent. A deliberately failing spec run with `--screenshot-on-failure` in the bundle consumer test leaves `failure.png` while a passing spec leaves none.

## Documentation

- `docs/specs.adoc`, "Steps" (reference): `screenshot` row and valid name rules.
- `docs/test.adoc` (how-to): add "Take a screenshot" covering `.macos/specs/<spec>/`, content-only bounds, display scaling, `--screenshot-on-failure`, and why screenshots are never diffed in tests.
- `docs/tool.adoc`, "Commands" (reference): `--screenshot-on-failure` on `test`.
- `docs/extending.adoc`, "Add a look" (how-to): replace `screencapture -l` instructions with a `(screenshot)` step run in both appearances.
- Release notes: "`(screenshot "name")` in a spec, and `test --screenshot-on-failure`."

## Examples

All nine apps. The picture in each app's `README.md` comes from a `(screenshot ...)` step in one of its own specs, refreshed into `docs/images/` by the repo docs/examples script (`docs/extending.adoc` explains the refresh); Music (`examples/starter`) is first. No app's source changes, and drawing-surface compositing is tested in `tests/apps/surface`.

## Decisions

- **Capture content view only**: Exclude the window title bar so `Capture.swift` uses `NSView.bitmapImageRepForCachingDisplay(in:)` without touching private AppKit window-frame view classes.
- **Keep `.macos/specs/` untracked**: Screenshots are never committed beside `.scm` specs; `.macos/` remains git-ignored so uncompared images do not bloat commits or go stale.
- **Delete `failure.png` on pass**: When `0\tfailure-shot` captures at `@done`, `SpecRun` removes `failure.png` whenever `Spec.judge` passes so `.macos/specs/<spec>/failure.png` exists if and only if the spec failed.

## Acceptance Criteria

- [ ] `cli/Spec.roc` / `SpecRun.roc` (copied byte-identically to `scripts/src/`) validate `ShotName` (`from_str`, `from_quote`, `to_inspect`, `is_eq : _`, `[A-Za-z0-9_-]{1,64}`, not `"failure"`, unique per spec), support `--screenshot-on-failure`, clear `.macos/specs/<spec>/` before each run, and keep `failure.png` only on failed specs.
- [ ] `host/driver/Capture.swift` renders the content view plus CG trail and Metal surface layers into a PNG at the window's backing scale, handles zero-sized views and I/O failures without crashing, and captures on early failures, `await-work` timeouts, and `@done` under `0\tfailure-shot`.
- [ ] `tests/star/spec/correctness.roc` verifies `ShotName` path safety and duplicate rejection; `examples/starter`, `tests/apps/surface`, and consumer failure-shot tests pass.
- [ ] `docs/specs.adoc`, `docs/test.adoc`, `docs/tool.adoc`, and `docs/extending.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Capture a screenshot or record a demo" and "Runner boundary"
- https://developer.apple.com/documentation/appkit/nsview/cachedisplay(in:to:)
- https://developer.apple.com/documentation/appkit/nsview/bitmapimagerepforcachingdisplay(in:)
- https://developer.apple.com/documentation/appkit/nsbitmapimagerep/representation(using:properties:)
