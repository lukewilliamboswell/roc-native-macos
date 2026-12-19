---
title: Show a badge and progress on the Dock tile
area: windows
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Host.swift, host/App.swift, host/Dump.swift, host/interfaces.json, tests/star/window, tests/apps/windows, examples/todos, examples/todos/tests/star, docs/ui.adoc, docs/desktop.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, examples/releases]
---

An app can put a short badge on its Dock icon, such as a count of unread items, and show the progress of long work there, so the user sees both while the app is behind other windows. Today the host never touches the Dock tile (`dockTile` does not appear in `host/`), and the only progress an app can show is a bar inside its window (`platform/Ui.roc:686-723`).

## Proposed API

```roc
## Progress of work that may have a measurable size.
Progress := [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

## What the app's Dock icon shows beside the icon itself.
DockTileProps(ctx) := {
	badge : Signal(ctx, [NoBadge, Badge(Str)]) ?? Engine.const(NoBadge),
	progress : Signal(ctx, Progress) ?? Engine.const(Idle),
}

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

`Progress` is the type roc-native-windows has (`platform/Ui.roc:815`), with the same three cases. Where it goes differs. On Windows it is `taskbar_progress`, a prop of `Ui.window` (`platform/Ui.roc:97`), because each window has a taskbar button. A Mac app has one Dock tile however many windows it has, so the tile is an element of its own that an app mounts once. The badge is new: roc-native-windows has no badge.

A `Determinate` value whose `completed` is above its `total` shows a full bar, and a `total` of 0 shows an empty one. `Ui` decides that, and the host draws the two numbers it is sent.

Windows gates the taskbar behind `Grants.taskbar`. This issue proposes no grant: see the open question.

## Host work

`Ui.dock_tile` is an `Engine.element("ui-dock-tile", attrs, [])` with no view and no place in its parent's stack. Its attributes are `badge` (`none`, or `text:` and the label) and `progress` (`idle`, `indeterminate`, or `determinate C T`). A second mounted `ui-dock-tile` is a fatal error that says an app has one Dock tile.

The badge is `NSApp.dockTile.badgeLabel`, set to the label or to nil.

AppKit has no progress API for the Dock tile, so the host draws it. While `progress` is not `idle`, the tile's `contentView` is a view of the host's that draws `NSApp.applicationIconImage` and, across the bottom of the icon, an `NSProgressIndicator` in bar style. The host calls `dockTile.display()` after each change, because Apple's documentation says Cocoa does not redraw a tile's content view by itself. An `indeterminate` bar needs frames, so the host redraws the tile from a timer while it shows, a few times a second, and stops the timer on any other value. On `idle` the host sets `contentView` to nil and the tile returns to the app's icon. The badge and the bar can show together.

Removing the element, or ending the app, clears the badge and the bar. A reload does the same before the fresh mount (`host/App.swift:76-85`).

Everything runs on the main thread: attribute changes arrive in a batch inside `apply`, and the timer is a main-thread timer like the host's others.

`NSProgressIndicator` and `NSImage` are in the AppKit entry of `host/interfaces.json`. The build's audit says whether `NSDockTile` or another symbol joins it.

This needs nothing from the host's structure: the tile belongs to the app, and the element can sit anywhere in the one node tree.

## Modelling

Quint. This issue adds no state machine: the tile shows the last values written, and the one piece of derived state is the redraw timer, which runs exactly while the progress is `indeterminate` and an element is mounted. A host test (see "Unit-test the Swift host in the check gate") checks that through mount, each progress value, unmount and reload.

roc-star. `tests/star/window/correctness.roc` gains the tile's words; the first issue of this area to land creates the `window` family. Over generated `Progress` values, the word's two numbers satisfy `completed <= total` whatever the input, `Idle` and `Indeterminate` keep their own words, and a `Badge` of any text, including one that reads `none`, never produces the word for `NoBadge`. The suite of To-Do (`examples/todos`), `examples/todos/tests/star/correctness.roc`, gains a check over generated lists that the badge is absent exactly when `Todos.remaining` is 0 and otherwise reads as that count. The suite of Releases (`examples/releases`) gains a check that a download's progress is `Determinate` with `completed <= total` when the server gave a length and `Indeterminate` when it gave none. `tests/star/window/perf.roc` gains the progress word with `max_growth: Constant`, and `examples/todos/tests/star/perf.roc` the count over 250 to 8,000 tasks with `max_growth: Linear`.

## Tests

A driven run must not change the person's real Dock, so in a spec the host records the badge and the progress and sets neither. The element is in the tree, so a dump shows it where it is mounted, as `(dock-tile :badge "3" :progress "determinate 40 100")`, and the existing expectations read it. No new step or locator is needed.

To-Do has a spec that adds two tasks and completes one, expecting the badge after each step. Releases has a spec that starts a download, which a spec holds (`docs/apps.adoc:735-744`), expects the tile's progress while it is pending, answers it with `(run-effect 1)` and expects the tile idle. The fixture app `tests/apps/windows`, which this issue adds if no earlier one has, covers a second tile, which is a fatal error.

`platform/Ui.roc` gets `expect`s for one word of each attribute.

## Documentation

- `docs/ui.adoc`, a new "The Dock tile" section after "The window" (reference): the builder and its defaults; that an app mounts one; that a badge is short text; the two clamping rules for `Determinate`; that the badge and bar clear when the element is removed or the app ends; that the bar is the host's drawing over the app's icon.
- `docs/desktop.adoc` (how-to): a new section, "Show a count or progress on the Dock icon", that walks through To-Do's badge and Releases' download bar.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-dock-tile` and its two attributes. `docs/architecture.adoc`, "Effects and threads" (explanation): the redraw timer.
- `docs/specs.adoc`, "Dumps" (reference): the dumped form, and that a spec never changes the real Dock.
- Release notes: "`Ui.dock_tile` shows a badge and progress on the app's Dock icon."

## Examples

To-Do (`examples/todos`) takes the badge as a leaf change: its Dock icon carries the count of open tasks, as a task app's does, and none when the list is done. The new code is one `Ui.dock_tile` beside the window's content, with a comment that says why zero shows no badge.

Releases (`examples/releases`) takes the progress, once "Replace http-fetch with Releases, a browser of a project's releases" has given it a download: the bar on the Dock icon follows the file being fetched, so the user can switch away and still see it. Its comments say how the transfer's progress reports become a `Progress` value, and what an app with several jobs at once would show.

Both `README.md` files link to "Show a count or progress on the Dock icon".

## Open questions

- A grant. Windows asks an app to declare `Grants.taskbar` before it can use the taskbar. The Dock tile is the app's own icon and nothing outside the app is reached; this research found no permission that macOS asks of the user for a badge set through `NSDockTile`. I recommend no grant. If the `Grants` module is ported with a rule that every desktop surface is declared, add `Grants.dock` then.
- The bar's look is the host's choice, since AppKit offers none. I recommend the system's bar indicator over the icon's bottom edge, the convention Mac apps follow, and no props for it.

## References

- roc-native-windows: `docs/ui.adoc` ("Window chrome"), `platform/Ui.roc:90-97`, `:273`, `:815`, `host/src/taskbar.rs`.
- https://developer.apple.com/documentation/appkit/nsdocktile
- https://developer.apple.com/documentation/appkit/nsdocktile/badgelabel
- https://developer.apple.com/documentation/appkit/nsdocktile/contentview
- https://developer.apple.com/documentation/appkit/nsdocktile/display()
- https://developer.apple.com/documentation/appkit/nsapplication/docktile
- https://developer.apple.com/documentation/appkit/nsapplication/applicationiconimage
