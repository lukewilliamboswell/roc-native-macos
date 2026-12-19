---
title: Add a status bar to a window's bottom edge
area: windows
kind: feature
size: S
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Host.swift, host/Views.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, tests/apps/windows]
---

A window can show a status bar that stays at its bottom edge: a count of items, a sync state, the path of a selection. Today everything an app draws is inside the window's page, one scroll view that fills the content view (`host/Host.swift:86-126`). When the content needs more room than the screen has, the whole page scrolls (`docs/ui.adoc:555-562`), and a bar the app puts at the bottom of its root stack scrolls away with it.

## Proposed API

```roc
WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	status_bar : [NoStatusBar, StatusBar(Elem(ctx))] ?? NoStatusBar,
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

The prop and its two tags are the ones `Ui.window` has on Windows (roc-native-windows `platform/Ui.roc:95`). Windows fills it with `Dashboard.status_bar`, a Fluent component of a primary pane and fixed-width trailing panes. This platform has no such component, and none is needed: a bar is any element, usually an `hstack` of small texts, and `Ui.spacer` and `squeeze` already say which text gives way when the window is narrow.

## Host work

With `StatusBar(bar)`, `Ui.window` adds a second child to `ui-window`: a `ui-status-bar` element holding `bar`. The host gives it a horizontal `NSStackView` with the insets of a bottom bar (8 points at the sides, 4 above and below) and a separator along its top edge, an `NSBox` as `Ui.divider` uses.

The bar is a sibling of the page in the window's content view. It is pinned to the content view's leading, trailing and bottom edges, and the page's bottom edge is pinned to the bar's top, where it is pinned to the content view's bottom today (`host/Host.swift:111-115`). So the bar never scrolls.

`sync` measures the page's document to size the window (`host/Views.swift:918-924`). With a bar, the window's height is the document's fit plus the bar's height, and the minimum width is the larger of the document's and the bar's. The room a window has (`windowRoom`) is unchanged, so on a small screen the page gets what is left after the bar.

A `ui-status-bar` anywhere but directly under `ui-window`, or a second one, is a fatal error naming `Ui.window`'s `status_bar`.

A sheet has no status bar (see "Present a sheet on a window with Ui.sheet"). Everything runs on the main thread, and no new symbols are expected in `host/interfaces.json`: `NSStackView` and `NSBox` are in the catalog.

This needs the content view's layout (page, and now bar) to belong to a window, the same requirement as "Add Ui.window to set a window's title, size limits and starting placement".

## Modelling

Quint. This issue adds no state machine: the bar is layout, and its height is one more term in the content's fit, which `models/window_frame.qnt` takes as an input.

roc-star. This issue adds no suite. `Ui.window` gains no logic here, only a second child, which an `expect` in `platform/Ui.roc` covers. The text Contacts shows in its bar is that app's count line, which its own suite already checks ("Polish contacts into an address book").

## Tests

A dump shows the bar as a `(status-bar …)` node after the window's content, and a new locator `(status-bar)` scopes a step to it, as in `(expect-text (within (status-bar) (text "12 of 204")) "12 of 204")`.

The fixture app `tests/apps/windows` has the specs. One changes a text in the bar and expects it, then sets `(screen-size 600 300)` so the page scrolls, and expects the dump to show the bar inside the window's height. The others cover a bar wider than the page and a second bar, which is a fatal error.

## Documentation

- `docs/ui.adoc`, "The window" (reference): the prop and its default; that the bar stays in view when the page scrolls; that it takes any element and gets a bottom bar's insets and a separator; that a sheet has none.
- `docs/windows.adoc` (how-to): a new section, "Keep a status line in view", with the prop and an `hstack` of two texts in it.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-status-bar`. "Layout" (explanation): the bar beside the page, and its part in the window's size.
- `docs/specs.adoc`, "Locators" and "Dumps" (reference): `(status-bar)`.
- Release notes: "`Ui.window`'s `status_bar` keeps a bar at the window's bottom edge."

## Examples

This issue ships with the fixture `tests/apps/windows` and no example of its own.

Its home is Contacts (`examples/contacts`). The feature is covered in the fixture, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", where the count line ("12 of 204") moves from the page into a status bar. This issue adds nothing to Contacts. The comments on that code say why the count belongs to the window's edge and what an app with nothing to count would put there.

## Open questions

- An app whose main content is a scroll area or list can already keep a bar in view by putting it after that element in its root stack, because the scroll area takes the slack. The prop earns its place for the other case, a page that scrolls, and for one standard look. I recommend adding it, after the larger window work.
- AppKit's `setContentBorderThickness(_:for:)` draws a bottom border as window chrome, but the bar's content still needs a view. I recommend the plain view with a separator alone, which holds any element and needs no second mechanism.

## References

- roc-native-windows: `docs/ui.adoc` ("Window chrome"), `platform/Ui.roc:95`, `:180-183`; `examples/files/src/main.roc:197-205`.
- https://developer.apple.com/documentation/appkit/nswindow/setcontentborderthickness(_:for:)
- https://developer.apple.com/documentation/appkit/nsstackview
- https://developer.apple.com/documentation/appkit/nsbox
