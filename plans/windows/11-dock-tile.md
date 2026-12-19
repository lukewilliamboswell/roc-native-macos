---
title: Show a badge and progress on the Dock tile
area: windows
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/app/Host.swift, host/app/App.swift, host/core/Settings.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/DockTileTests.swift (new), tests/star/window/, tests/apps/windows/, examples/todos/, examples/todos/tests/star/, examples/releases/, examples/releases/tests/star/, docs/ui.adoc, docs/desktop.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, docs/search-config.tsv]
---

An app can put a short badge on its Dock icon, such as a count of unread items, and show progress of long work there while behind other windows. Today the host never touches `NSApp.dockTile`, and the only progress indicator is inside the window (`platform/Ui.roc`).

## Proposed API

```roc
## Progress of work that may have a measurable size.
Progress : [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

## Short text shown on the Dock icon's badge, or none.
DockBadge : [NoBadge, Badge(Str)]

## What the app's Dock icon shows beside the icon itself.
DockTileProps(ctx) := {
	badge : Signal(ctx, DockBadge) ?? Engine.const(NoBadge),
	progress : Signal(ctx, Progress) ?? Engine.const(Idle),
}

## Pure word codecs shared with `Ui.dock_tile` and `tests/star/window/`.
dock_badge_word : DockBadge -> [Absent, Word(Str)]
dock_progress_word : Progress -> Str
parse_dock_progress_word : Str -> Try(Progress, [BadProgressWord(Str)])

## The app's Dock tile. It takes no room in the layout, and an app mounts
## at most one, anywhere in its tree or beside the windows of `Ui.windows`.
dock_tile : DockTileProps(ctx) -> Elem(ctx)
```

```roc
Ui.dock_tile({
	badge: cells.left.signal().map(|count| if (count == 0) NoBadge else Badge(count.to_str())),
	progress: cells.sync.signal(),
})
```

`Progress` matches `roc-native-windows` (`platform/Ui.roc`) and is shared with `Ui.progress_bar` and `Ui.progress_spinner`. On Windows, progress lives on `Ui.window` as `taskbar_progress`; on macOS an app has one Dock icon regardless of window count, so `Ui.dock_tile` is its own element mounted once. The badge is macOS-only.

Pure boundary clamping in `dock_progress_word`:

- `Idle` encodes to `"idle"`; `Indeterminate` encodes to `"indeterminate"`.
- `Determinate({ completed, total })`: if `total == 0`, clamp to `"determinate 0 1"` (empty bar, non-zero denominator); if `completed > total`, clamp to `"determinate ${total.to_str()} ${total.to_str()}"` (100% full bar); otherwise `"determinate ${completed.to_str()} ${total.to_str()}"`. Thus decoded pairs always satisfy `total >= 1` and `completed <= total`.
- `dock_badge_word`: `NoBadge` returns `Absent`; `Badge("")` returns `Absent` (so an empty badge clears rather than showing a blank pill); non-empty `Badge(text)` returns `Word("text:${text}")` after stripping NUL bytes (`0x00`), so `Badge("none")` never collides with `NoBadge`.

## Host work

`Ui.dock_tile` is an `Engine.element("ui-dock-tile", attrs, [])` with no view and no place in its parent's stack. Its attributes are `badge` (`none` when absent, or `text:` + UTF-8 label) and `progress` (`idle`, `indeterminate`, or `determinate C T`). Mounting a second `ui-dock-tile` at once is a `fatal` error ("an app mounts at most one Ui.dock_tile"). Any `ui-dock-tile` attribute outside this grammar (`C > T` or `T == 0` in `determinate C T`, or unknown prefix) is a `fatal` error.

On `@MainActor`:

- `NSApp.dockTile.badgeLabel` is set to the decoded string, or `nil` when absent.
- AppKit has no built-in Dock progress bar, so while `progress` is not `idle`, `NSApp.dockTile.contentView` is set to a host `DockTileView` (`128x128` view drawing `NSApp.applicationIconImage` and an `NSProgressIndicator` in `.bar` style across the bottom edge). For `determinate C T`, `indicator.isIndeterminate = false`, `minValue = 0`, `maxValue = Double(max(T, 1))`, and `doubleValue = Double(min(C, T))` (using `Double` means values above `2^53` round low bits without affecting visible bar fraction). After every change, the host calls `NSApp.dockTile.display()`.
- While `progress` is `indeterminate` and mounted in a live run, a `@MainActor` timer fires at 100 ms intervals (`10 Hz`) to advance and call `dockTile.display()`. Switching to `idle` or `determinate`, unmounting `ui-dock-tile`, `Host.retire()` (`reload()`), or `Host.stop()` invalidates the timer, clears `badgeLabel = nil` and `contentView = nil`, and calls `dockTile.display()`.
- When `Settings.current.screen == .virtual` (`ROC_SPEC`), the host records the decoded badge and progress state on `Host` without touching `NSApp.dockTile` or starting the redraw timer, so specs never alter the real Dock or fire background ticks.

`NSProgressIndicator` and `NSImage` are already in `host/interfaces.json`. If the build audit flags `_OBJC_CLASS_$_NSDockTile` or selectors, `_OBJC_CLASS_$_NSDockTile` joins `AppKit` in `host/interfaces.json` with `https://developer.apple.com/documentation/appkit/nsdocktile` as evidence.

## Modelling

Quint: none. The tile holds no async or interleaved state: attributes apply on `@MainActor`, last write wins, and the one derived invariant (the 10 Hz redraw timer runs iff `progress == .indeterminate && mounted && !retired && !driven`) is verified in `host/tests/DockTileTests.swift` across mount, every `Progress` transition, unmount, and `reload()`.

roc-star: `tests/star/window/correctness.roc` adds Dock tile targets:

- Over generated `Progress` values (including `0`, `U64.max`, `completed > total`, and `total == 0`), `parse_dock_progress_word(dock_progress_word(p))` always succeeds with `total >= 1` and `completed <= total`, and `Idle`/`Indeterminate` never collide with `Determinate`.
- Over generated `Badge(text)` (including `""`, `"none"`, `"text:none"`, newlines, and > 1 KB strings), `dock_badge_word` returns `Absent` iff `NoBadge` or `Badge("")`, and never collides between `NoBadge` and non-empty badges.
- `examples/todos/tests/star/correctness.roc` checks that `Todos.remaining == 0` produces `NoBadge` and `> 0` produces `Badge(count.to_str())`.
- `examples/releases/tests/star/correctness.roc` checks that a download's `Progress` is `Determinate` with `completed <= total` when `Content-Length` is known and `Indeterminate` when unknown.
- `tests/star/window/perf.roc` measures `dock_progress_word` (`max_growth: Constant`) and `dock_badge_word` over badges of 1 to 4,096 bytes (`max_growth: Linear`); `examples/todos/tests/star/perf.roc` measures the remaining-count badge over 250 to 8,000 tasks (`max_growth: Linear`).

## Tests

In specs, `Host.dumpWindow()` prints `(dock-tile :badge "3" :progress "determinate 40 100")` (omitting `:badge` when absent and `:progress` when `idle`), and existing expectations read it.

- To-Do (`examples/todos`): add two tasks and complete one, expecting the badge after each step.
- Releases (`examples/releases`): start a held download (`docs/specs.adoc`, "Effects"), expect `:progress "indeterminate"` or `"determinate ..."`, answer with `(run-effect 1)`, and expect idle.
- `tests/apps/windows`: mounting two `ui-dock-tile` elements stops with `fatal`.
- `host/tests/DockTileTests.swift`: verifies timer start/stop across `Idle` -> `Indeterminate` -> `Determinate` -> unmount -> `reload()`.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented `expect`s for clamping, zero `total`, empty badge, `"none"` badge, and `parse_dock_progress_word` failure cases.

## Documentation

- `docs/ui.adoc`, new "The Dock tile" section after "The window" (reference): `Ui.dock_tile`, `DockTileProps`, `Progress`, `DockBadge`, single-instance limit, clamping rules (`total == 0`, `completed > total`), empty badge clearing, and cleanup on unmount/exit. Add `dock_tile`, `DockBadge`, `Progress` to `docs/search-config.tsv`.
- `docs/desktop.adoc` (how-to): new section "Show a count or progress on the Dock icon", walking through To-Do's badge and Releases' download progress bar.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-dock-tile` and its two attributes. `docs/architecture.adoc`, "Effects and threads" (explanation): the 10 Hz redraw timer and spec isolation.
- `docs/specs.adoc`, "Dumps" (reference): `(dock-tile ...)` form and real Dock isolation.
- Release notes: "`Ui.dock_tile` shows a badge and progress on the app's Dock icon."

## Examples

To-Do (`examples/todos`) shows its open task count on the Dock icon (`NoBadge` when 0), with a comment explaining why zero clears the badge. Releases (`examples/releases`, after "Replace http-fetch with Releases, a browser of a project's releases") drives the Dock progress bar from active downloads, with comments explaining `Content-Length` handling. Both `README.md` files link to "Show a count or progress on the Dock icon".

## Decisions

`Ui.dock_tile` requires no `Grants` entry because `NSApp.dockTile` modifies only the app's own icon and touches no user data or macOS TCC permission. The host owns the Dock progress bar rendering, drawing a standard bar-style `NSProgressIndicator` across the bottom edge of `NSApp.applicationIconImage` with no extra styling props.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `Progress`, `DockBadge`, `DockTileProps`, `dock_tile`, `dock_badge_word`, `dock_progress_word`, and `parse_dock_progress_word`, clamping `completed > total` and `total == 0` -> `determinate 0 1`, with `##`-documented `expect`s.
- [ ] Host updates `NSApp.dockTile.badgeLabel` and `contentView` (`DockTileView` with `NSProgressIndicator`) on `@MainActor`, runs the 10 Hz redraw timer only while `indeterminate && mounted && !driven`, stops on `reload()`/`stop()`/unmount, and skips real Dock writes when `Settings.current.screen == .virtual`.
- [ ] Mounting two `ui-dock-tile` nodes or sending malformed `badge`/`progress` attributes stops with `fatal`.
- [ ] `host/tests/DockTileTests.swift` passes under plain, ASan, and TSan builds; `tests/star/window/{correctness,perf}.roc`, `examples/todos/tests/star/`, `examples/releases/tests/star/`, To-Do/Releases specs, and `tests/apps/windows` duplicate-tile failure spec pass.
- [ ] `docs/ui.adoc`, `docs/desktop.adoc`, `docs/architecture-views.adoc`, `docs/architecture.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Window chrome"), `platform/Ui.roc` (`Progress`, `taskbar_progress`), `host/src/taskbar.rs`.
- `NSDockTile`: https://developer.apple.com/documentation/appkit/nsdocktile
- `NSDockTile.badgeLabel`: https://developer.apple.com/documentation/appkit/nsdocktile/badgelabel
- `NSDockTile.contentView`: https://developer.apple.com/documentation/appkit/nsdocktile/contentview
- `NSDockTile.display()`: https://developer.apple.com/documentation/appkit/nsdocktile/display()
- `NSApplication.dockTile`: https://developer.apple.com/documentation/appkit/nsapplication/docktile
- `NSApplication.applicationIconImage`: https://developer.apple.com/documentation/appkit/nsapplication/applicationiconimage
