---
title: Add a status bar to a window's bottom edge
area: windows
kind: feature
size: S
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/WindowHost.swift, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, tests/apps/windows/]
---

A window can show a status bar pinned to its bottom edge: an item count, a sync state, or a selection summary. Today everything an app draws lives inside `WindowHost.page` (`host/window/WindowHost.swift`), so when content taller than the screen scrolls, a footer inside the root stack scrolls out of view.

## Proposed API

```roc
## Optional bar pinned at the bottom of a window.
WindowStatusBar(ctx) : [NoStatusBar, StatusBar(Elem(ctx))]

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	status_bar : WindowStatusBar(ctx) ?? NoStatusBar,
}
```

```roc
Ui.window(
	{
		status_bar: StatusBar(
			Ui.hstack(
				{ spacing: 12 },
				[
					Ui.text(count_line(), { style: Footnote, color: SecondaryLabel }),
					Ui.spacer(),
					Ui.text(cells.sync.signal(), { style: Footnote, color: SecondaryLabel }),
				],
			),
		),
	},
	content,
)
```

`WindowStatusBar` matches `Ui.window`'s `status_bar` prop on Windows (`roc-native-windows/platform/Ui.roc`). macOS uses any `Elem(ctx)` (typically an `hstack` of `Footnote` texts with `Ui.spacer` and `squeeze`) instead of Fluent's fixed-pane `Dashboard.status_bar`.

## Host work

With `StatusBar(bar)`, `Ui.window` adds a second child to `ui-window`: `ui-status-bar` wrapping `bar`.

On `@MainActor` inside `WindowHost` (`host/window/WindowHost.swift` / `host/window/Views.swift`):

- `ui-status-bar` creates a transparent container holding a `1 pt` top `NSBox` separator (`.separator`) and a horizontal `NSStackView` with standard bottom-bar edge insets (`8 pt` horizontal, `4 pt` vertical). It sits as a sibling of `WindowHost.page` inside `ContentView`, pinned to leading, trailing, and bottom edges. While mounted, `page.bottomAnchor` switches from `content.bottomAnchor` to `statusBar.topAnchor`; when unmounted (for example via `Engine.when`), `page.bottomAnchor` switches back to `content.bottomAnchor`.
- In `WindowHost.sync`, total window content height is `document.fittingSize.height + statusBarHeight`, and minimum width is `max(document.fittingSize.width, statusBarMinWidth)`. `windowRoom()` is unchanged, so when content exceeds `windowRoom.height - statusBarHeight`, `page` scrolls while the status bar stays fixed at the bottom edge.
- Mounting `ui-status-bar` outside `ui-window`, inside `ui-sheet`, with `!= 1` view-bearing child, or mounting a second `ui-status-bar` on the same window stops with `fatal` naming `Ui.window`'s `status_bar`. Sheets never include a status bar (`Ui.sheet`).

No new symbols join `host/interfaces.json` (`NSStackView` and `NSBox` are already in the catalog).

## Modelling

Quint: none. `ui-status-bar` adds no async or interleaved state; its height is a static layout term added to `content.fittingSize` in `WindowHost.sync`, which `models/window_frame.qnt` models via `fit`.

roc-star: none. `Ui.window` adds one wrapper child (`ui-status-bar`) with no new word parser or serializer, covered by `##`-documented `expect`s in `platform/Ui.roc` and specs in `tests/apps/windows`.

## Tests

- `Host.dumpWindow()` (`host/driver/Dump.swift`) prints `(status-bar ...)` after the window's content subtree when mounted.
- `(status-bar)` locator (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`, and `host/driver/Spec.swift`) scopes expectations: `(expect-text (within (status-bar) (text "12 of 204")) "12 of 204")`.
- `tests/apps/windows` specs: updating text inside the status bar, shrinking `(screen-size 600 300)` so `page` scrolls while `(status-bar)` remains fixed inside window height, a status bar wider than the page expanding minimum width, dynamic toggling of `StatusBar`/`NoStatusBar`, and `fatal` on a second `ui-status-bar`.
- `platform/Ui.roc`: `##`-documented `expect`s verifying `NoStatusBar` omits `ui-status-bar` and `StatusBar(...)` adds it as child 1.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `status_bar` prop, `WindowStatusBar`, default `NoStatusBar`, insets and top separator, non-scrolling behavior, and sheet exclusion. Add `WindowStatusBar` and `status_bar` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Keep a status line in view" showing `status_bar` with an `hstack`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-status-bar`; "Layout" (explanation): `page` vs `statusBar` constraints and window height math.
- `docs/specs.adoc`, "Locators" and "Dumps" (reference): `(status-bar)`.
- Release notes: "`Ui.window`'s `status_bar` keeps a bar at the window's bottom edge."

## Examples

Covered in `tests/apps/windows`. Contacts (`examples/contacts`) adopts `status_bar` in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", moving its count line ("12 of 204") into the bottom bar with explanatory comments.

## Decisions

`status_bar` stays a `WindowProps` field because pages that scroll as a whole need a window-level bottom bar with uniform insets and separator. Implementing it as a sibling `NSStackView` + `NSBox` separator below `page` holds arbitrary `Elem(ctx)` controls, integrates cleanly with Auto Layout and `NSVisualEffectView`, and avoids adding a second chrome mechanism via `setContentBorderThickness`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `WindowStatusBar` and `WindowProps.status_bar` (`NoStatusBar` default) with `##`-documented `expect`s.
- [ ] `WindowHost` pins `ui-status-bar` (`1 pt` `NSBox` separator + `NSStackView` with `8 pt`/`4 pt` insets) below `page`, rewires `page.bottomAnchor` cleanly across mount/unmount, adds `statusBarHeight` and `max(width)` to `sync`, and stops with `fatal` on invalid placement or duplicate bars.
- [ ] `cli/Spec.roc` (copied to `scripts/src/Spec.roc`), `host/driver/Spec.swift`, and `host/driver/Dump.swift` support `(status-bar)` scoping and `(status-bar ...)` dumps; `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Window chrome"), `platform/Ui.roc` (`status_bar`), `examples/files/src/main.roc`.
- `NSWindow.setContentBorderThickness(_:for:)`: https://developer.apple.com/documentation/appkit/nswindow/setcontentborderthickness(_:for:)
- `NSStackView`: https://developer.apple.com/documentation/appkit/nsstackview
- `NSBox`: https://developer.apple.com/documentation/appkit/nsbox
