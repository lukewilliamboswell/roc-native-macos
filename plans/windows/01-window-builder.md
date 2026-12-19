---
title: Add Ui.window to set a window's title, size limits and starting placement
area: windows
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, platform/Engine.roc (regenerated), platform/HostEffects.roc, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Views.swift, host/effects/Effects.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/drawing/Drawing.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, examples/todos/, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv, models/window_frame.qnt (new), host/tests/WindowFrameModelTests.swift (new), tests/star/window/ (new), tests/apps/windows/ (new)]
---

An app wraps its root in `Ui.window(props, content)` to title its window, give it a subtitle, open it at a chosen size and place, bound how far the user can resize it, or fix its size. Today `AppDelegate` and `WindowHost` (`host/app/App.swift`, `host/window/WindowHost.swift`) build one window with a fixed style mask and a 360 by 200 point rectangle, title it with the process name, and centre it. `sync` (`host/window/Views.swift`) fits the window to its content on every layout pass, makes the content's fit the minimum size, and sets no maximum. The one window setting an app can reach is `Engine.title` (`SERVICE_CMD` `106`, from "Take roc-signals engine 0.10.0 and own the platform's services").

## Proposed API

```roc
## The text in a window's title bar: the app's name, or the app's own text.
WindowTitle : [AppTitle, Title(Str)]

## One side of a size limit, in points of content.
BoundDim : [Unconstrained, Points(U32)]

## A size limit's two sides; name only the side that is bound.
WindowBoundAxes := {
	width : BoundDim ?? Unconstrained,
	height : BoundDim ?? Unconstrained,
}

## How small or how large the user can make a window's content.
WindowBounds : [Unbounded, Constrained(WindowBoundAxes)]

## Where a window opens and how big, read once when the window is made.
## `At` is the top-left corner of its frame, in points from the top-left
## corner of the primary display with y growing downwards; a display to
## the left of or above the primary one has negative coordinates. `FitContent`
## sizes the window to its content; `Size` is the content's size in points.
WindowStartup := {
	position : [SystemPosition, Centered, At({ x : I32, y : I32 })] ?? SystemPosition,
	size : [FitContent, Size({ width : U32, height : U32 })] ?? FitContent,
}

## Whether the user can drag the window's edges to resize it.
WindowResizing : [Resizable, FixedSize]

## A window's title bar, limits and starting placement.
WindowProps(ctx) := {
	title : Signal(ctx, WindowTitle) ?? Engine.const(AppTitle),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	startup : WindowStartup ?? {},
	min_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
	max_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
	resizing : WindowResizing ?? Resizable,
}

## Pure attribute codecs shared with `Ui.window` and `tests/star/window/`.
encode_window_title : WindowTitle -> Str
decode_window_title : Str -> Try(WindowTitle, [MalformedWindowTitle(Str)])
encode_window_bounds : WindowBounds -> Str
decode_window_bounds : Str -> Try(WindowBounds, [MalformedWindowBounds(Str)])
encode_window_startup_pos : [SystemPosition, Centered, At({ x : I32, y : I32 })] -> Str
decode_window_startup_pos : Str -> Try([SystemPosition, Centered, At({ x : I32, y : I32 })], [MalformedWindowPos(Str)])
encode_window_startup_size : [FitContent, Size({ width : U32, height : U32 })] -> Str
decode_window_startup_size : Str -> Try([FitContent, Size({ width : U32, height : U32 })], [MalformedWindowSize(Str)])

## The app's window, as its outermost element.
window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.window(
	{
		subtitle: cells.left.signal().map(items_left),
		startup: { size: Size({ width: 520, height: 640 }) },
		min_size: Engine.const(Constrained({ width: Points(360), height: Points(300) })),
	},
	content,
)
```

`WindowTitle`, `WindowStartup`, `WindowBounds`, and `BoundDim` follow `roc-native-windows`, with four differences: `Dip` is `Points` (matching AppKit and `Ui`), `SystemSize` is `FitContent`, `At` uses points from the primary display's top-left corner, and `subtitle` and `resizing` are new. `Ui.window` stays optional: an app whose root is a plain stack keeps today's default window.

## Host work

`Ui.window` builds `Engine.element("ui-window", attrs, [content])`. The element has no view (`shownNode` unwraps `content`), and must be the sole outermost element under the root stack; any nested `ui-window` or sibling alongside `ui-window` stops with `fatal` ("Ui.window must be the outermost element").

Attribute grammar (`platform/UiWords.roc`, matching `roc-native-windows/platform/Ui.roc`):

| Attribute | Values | AppKit |
|---|---|---|
| `window-title` | `app`, or `text:` and the title | `NSWindow.title` |
| `subtitle` | text; empty removes it | `NSWindow.subtitle` |
| `min-size`, `max-size` | `unbounded`, or `W,H` with `unconstrained` for an open side | `contentMinSize`, `contentMaxSize` |
| `startup-position` | `system`, `centered`, or `X,Y` | `center()`, or `setFrameTopLeftPoint` converted from top-left origin |
| `startup-size` | `fit`, or `W,H` | `setContentSize` (minimum 1x1 pt) |
| `resizing` | `resizable`, `fixed` | `.resizable` in `styleMask` |

Any attribute value outside this grammar stops with `fatal` naming the attribute. Zero-point dimensions (`Points(0)` or `Size` width/height `0`) clamp to at least `1` pt before `setContentSize`; negative or non-numeric tokens stop with `fatal`.

Retiring `Engine.title`: remove `Engine.title` from `platform/HostEffects.roc`, regenerate the generated `platform/Engine.roc` facade via `blueprint run build -- engine` (`scripts/src/Facade.roc`, never hand-edited), mark `SERVICE_CMD` `106` retired in `docs/wire-numbers.adoc`, and make `106` a `fatal` error in `ServiceTable` (`host/effects/Effects.swift`).

`AppTitle` reads `CFBundleDisplayName` (set by `cli/App.roc`), or `ProcessInfo.processInfo.processName` in a bare program.

Sizing and limit clamping in `WindowHost.sync` (`host/window/WindowHost.swift` / `host/window/Views.swift`):

- `FitContent` keeps today's fit-to-content behavior unless a scroll area or list is present (`flexible`).
- `Size` opens at that content size clamped to `[1, windowRoom]` and only grows afterwards when content outgrows it.
- Effective minimum per axis = `min(room, max(fit, minSize))` (for `Unbounded`, `minSize = 0`).
- Effective maximum per axis = `min(room, max(effectiveMin, maxSize))` (when `min_size > max_size`, `effectiveMax` rises to `effectiveMin`).
- Current content size is clamped into `[effectiveMin, effectiveMax]`; content larger than `effectiveMax` scrolls in `WindowHost.page`. Changing `min-size` or `max-size` while open re-clamps immediately.
- `WindowHost` maintains the 20 pt root stack padding (removed later only when `Ui.panes` is root).

`startup` applies once when `ui-window` mounts, before the window is shown. A `reload()` mounts a fresh engine into the existing `WindowHost` (`host/app/App.swift`) and skips `startup`, keeping the user's window position and size. For `At({ x, y })`, `primary = NSScreen.screens.first?.frame` converts `appKitY = primary.maxY - CGFloat(y)`; the frame is clamped into the `visibleFrame` of the nearest screen in `NSScreen.screens` (skipped safely if `NSScreen.screens` is empty in headless runs).

Everything runs on `@MainActor`; attribute changes apply inside `apply` before `sync`. Immediately after constructing every programmatic `HostWindow`, the host sets `window.isReleasedWhenClosed = false` (including fixing the existing `HostWindow` construction in `host/app/App.swift`, currently `host/App.swift`): AppKit defaults programmatic `NSWindow` instances to `isReleasedWhenClosed = true`, which causes a double-release `EXC_BAD_ACCESS` on `close()` while Swift ARC still holds a reference. `host/interfaces.json` adds `_OBJC_CLASS_$_NSScreen` under `AppKit` with `https://developer.apple.com/documentation/appkit/nsscreen` as evidence (`NSWindow` is already in the catalog), plus any selector/class symbol reported by the build audit.

## Modelling

Quint: `models/window_frame.qnt` (`module window_frame_rules` with `const` bounds and `module window_frame`, replay only on `@MainActor`) models one window's content size against its limits.

- State: content `fit`, `minSize`, `maxSize`, screen `room`, window `contentSize`, `mode` (`FitContent` or `Size`), `flexible`, and `startupApplied`.
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `mountWindow`, `applyStartup`, `sync` (turn changed `fit`), `setLimits` (`min-size` or `max-size` changed), `userResize`, `refit` (screen changed), and `reload`.
- Invariants (`allInvariants`): `invSizeWithinLimits`, `invMaximumNeverBelowMinimum`, `invSizeFitsRoom`, `invStartupAppliedOnce` (across `reload`), `invFitContentFollowsFit`.
- Witnesses: `contentOutgrowsMaximumTest`, `minimumAboveMaximumTest`, `limitTightensUnderOpenWindowTest`, `smallScreenClampsStartupSizeTest`, `reloadKeepsUserSizeTest`.
- Host test: `host/tests/WindowFrameModelTests.swift` replays generated traces against `WindowHost`'s pure sizing rule (callable without an `NSWindow`), restates all five witnesses, and runs a seeded random walk.

roc-star: `tests/star/window/correctness.roc` and `perf.roc`:

- Over generated `WindowTitle` (including `Title("app")`, `""`, `:`, `\n`), `WindowBounds`, and `WindowStartup`, every encoded attribute decodes back to the exact source value (`decode_*(encode_*(v)) == Ok(v)`), `Title("app")` never encodes to `"app"`, and malformed strings return `Err(...)` without crashing.
- `perf.roc`: `encode_window_title` over 64 to 65,536 byte titles declares `max_growth: Linear`; `encode_window_bounds` and `encode_window_startup_*` declare `max_growth: Constant`.

## Tests

- To-Do (`examples/todos`): add a task and expect the subtitle to update; run `(window-size 100 100)` and expect the window clamped to its `min_size` (`(window-size W H)` in `host/drawing/Drawing.swift` routes through the same clamping path as user resize).
- `tests/apps/windows`: `FixedSize` window, content taller than `max_size` (scrolls), `min_size > max_size`, `At` positions on- and off-screen using `(screen-size W H)` (`SpecScreen.room` in `host/driver/Spec.swift`), and fatal error for nested `ui-window`.
- `Host.dumpWindow()` (`host/driver/Dump.swift`) adds `:title "…"` and `:subtitle "…"` only when set by `Ui.window`, keeping existing dumps unchanged.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented happy and negative `expect`s for every attribute codec.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `Ui.window`, `WindowProps`, `WindowStartup`, `WindowBounds`, `WindowTitle`, `WindowResizing`, defaults, outermost rule, sizing/clamping rules, `At` coordinates, bare program `AppTitle`, and removal of `Engine.title`. Add `window`, `WindowProps`, `WindowStartup`, `WindowBounds`, `WindowTitle`, `WindowResizing` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Title and size the window", walking through To-Do's `Ui.window` call and resize behavior.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-window` attribute grammar; "Layout" (explanation): limits in `sync`.
- `docs/specs.adoc`, "Dumps" and "Drawing surfaces and audio" (reference): `:title`, `:subtitle`, and `(window-size W H)` clamping.
- `docs/wire-numbers.adoc`: mark `SERVICE_CMD` `106` (`Engine.title`) retired.
- `docs/conventions.adoc`, "The models" (reference): add `models/window_frame.qnt` (replay only).
- Release notes: "`Ui.window` sets a window's title, subtitle, size limits and starting size and place. Breaking: `Engine.title` is removed; set `title` on `Ui.window`."

## Examples

To-Do (`examples/todos`) wraps its root in `Ui.window`: `AppTitle`, dynamic subtitle `"3 items left"`, `startup: { size: Size({ width: 520, height: 640 }) }`, and `min_size` keeping the entry field and filter visible. Comments explain why the count is a subtitle, why `min_size` has those bounds, and how a document app sets `Title(...)`. `examples/todos/README.md` links to "Title and size the window".

## Decisions

`Engine.title` (`SERVICE_CMD` `106`) is removed so window titling has a single home on `Ui.window`'s `title` prop instead of a global command that breaks down with multiple windows, documented as a breaking line in the release notes. Both `resizing: FixedSize` and `min_size`/`max_size` stay: `FixedSize` removes `.resizable` from `styleMask` (hiding the resize cursor and disabling zoom), while size limits allow locking one axis or bounding resize range. Every programmatic `HostWindow` sets `isReleasedWhenClosed = false` immediately at construction so ARC owns its lifetime cleanly and `close()` never triggers an extra release.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `WindowTitle`, `BoundDim`, `WindowBoundAxes`, `WindowBounds`, `WindowStartup`, `WindowResizing`, `WindowProps`, `window`, and pure `encode_window_*`/`decode_window_*` codecs with `##`-documented happy and negative `expect`s.
- [ ] `Engine.title` is removed from `platform/HostEffects.roc`, `platform/Engine.roc` is regenerated via `blueprint run build -- engine` (`scripts/src/Facade.roc`, never hand-edited), `SERVICE_CMD` `106` is marked retired in `docs/wire-numbers.adoc`, and receiving `106` in `ServiceTable` triggers `fatal`.
- [ ] Every programmatic `HostWindow` sets `window.isReleasedWhenClosed = false` immediately after construction (including fixing existing `host/App.swift` / `host/app/App.swift`), preventing double-release `EXC_BAD_ACCESS` on `close()`.
- [ ] `WindowHost` applies `startup` once before show (preserving user placement on `reload()`), clamps `At` frames to the nearest screen in `NSScreen.screens`, enforces `effectiveMin <= size <= effectiveMax <= room` in `sync` and `(window-size ...)`, toggles `.resizable` via `resizing`, and stops with `fatal` on nested/non-root `ui-window`.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSScreen` under `AppKit` with Apple docs evidence.
- [ ] `models/window_frame.qnt` passes `quint test` and `quint run --mbt` (all 5 invariants and 5 witnesses); `host/tests/WindowFrameModelTests.swift` passes trace replay, witnesses, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/window/{correctness,perf}.roc` (`Linear` title, `Constant` bounds/startup), To-Do specs, `tests/apps/windows` specs, `docs/`, `docs/search-config.tsv`, `blueprint run check`, and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc`, `host/src/surfaces.rs`.
- `NSWindow.title`, `subtitle`, `contentMinSize`, `contentMaxSize`, `styleMask`, `center()`, `setFrameTopLeftPoint(_:)`, `constrainFrameRect(_:to:)`: https://developer.apple.com/documentation/appkit/nswindow
- `NSScreen.screens`, `visibleFrame`: https://developer.apple.com/documentation/appkit/nsscreen
