---
title: Add a sidebar and an inspector to the window
area: collections
kind: feature
size: L
depends_on: ["Add Ui.split for two panes with a divider the user drags", "Add Ui.window to set a window's title, size limits and starting placement", "Give every app the standard App, File, Edit, View, Window and Help menus", "Add a window toolbar with Ui.toolbar", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Panes.swift, host/App.swift, host/Host.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, tests/star/collections, tests/apps/windows, models/window_panes.qnt, host/tests/WindowPanesModelTests.swift]
---

An app author can give the window the layout of Mail, Notes and Finder: a sidebar on the leading edge that runs the full height of the window under the title bar, the content beside it, and an inspector on the trailing edge. The user collapses each with the toolbar button, the View menu or by dragging its edge, and AppKit collapses the sidebar by itself when the window gets narrow. Today the window's content is one stack with 20 points of padding on every side (`host/Host.swift:84`), the window is sized to fit that content on every layout pass (`host/Views.swift:918-924`), and `examples/contacts` builds its sidebar from a fixed-width list in a stack (`examples/contacts/src/main.roc:50`).

## Proposed API

```roc
## Whether a side pane shows.
PaneState : [Shown, Collapsed]

## A sidebar or an inspector. Widths are points. `opening` is its state
## when nothing is remembered.
SidePaneProps(ctx) := {
	opening : PaneState ?? Shown,
	min_width : U32 ?? 180,
	max_width : U32 ?? 320,
	on_change : [Ignored, Handled(HandlerOf(ctx, PaneState))] ?? Ignored,
}

SidePane(ctx) : [NoPane, Pane(SidePaneProps(ctx), Elem(ctx))]

PanesProps(ctx) := {
	sidebar : SidePane(ctx) ?? NoPane,
	inspector : SidePane(ctx) ?? NoPane,
	remember : [Forget, Remember(Str)] ?? Forget,
}

## The window's content with a sidebar, an inspector or both. It must be
## the window's root element.
panes : PanesProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.panes(
	{ sidebar: Pane({}, Ui.table_list({ style: Automatic }, cells.contacts, { query, plan }, row)) },
	detail,
)
```

Windows answers the same need with `Dashboard.navigation_view`, which picks a 240-point side pane, a 48-point icon rail or a top bar from the window's width by breakpoints the app can read (roc-native-windows `platform/Dashboard.roc:172-204`, `docs/guide-shells-and-grids.adoc`). On macOS `NSSplitViewController` already does the adapting: a sidebar item collapses when the window is too narrow and overlays the content when the user asks for it back. So there is no breakpoint API and no rail here, and the pane's state is AppKit's. The app can hear it but does not set it, which is the one place this platform leaves a collapse uncontrolled: an app that forced `Shown` would fight the collapse AppKit makes on a narrow window.

## Host work

A new element, `ui-panes`, with one to three element children named by a `role` attribute (`sidebar`, `content`, `inspector`). When it is the window's root element the host mounts it as the window's whole content, without the root stack's padding and without the page's scroll view; anywhere else it is a fatal error that says so.

- The host makes an `NSSplitViewController` with one `NSSplitViewItem` per child: `init(sidebarWithViewController:)`, `init(viewController:)` for the content and `init(inspectorWithViewController:)`. Each wraps a plain `NSViewController` whose view holds the child's view pinned to its edges. These are the host's first view controllers.
- The window gains the full-size content view style, so the sidebar's material reaches the top of the window, and the sidebar item keeps `allowsFullHeightLayout`. `min_width` and `max_width` set the item's `minimumThickness` and `maximumThickness`.
- The split view controller is the split view's delegate, as AppKit requires. The host observes each item's `isCollapsed` and sends `change` at that pane with `shown` or `collapsed`. It writes nothing back.
- `remember: Remember(name)` sets the split view's `autosaveName`, so AppKit restores the panes as the user left them; `opening` applies when nothing is saved. A spec run ignores saved state.
- When a pane's state at mount differs from `opening`, because it was restored or because a reload mounted a new engine in a window whose pane the user had collapsed, the host sends `change` once so the app's first reading is true.
- The View menu gains "Show Sidebar" (`toggleSidebar(_:)`) and "Show Inspector" (`toggleInspector(_:)`) when the window has those panes. The toolbar gains AppKit's standard items `toggleSidebar` and `toggleInspector`, with `sidebarTrackingSeparator` and `inspectorTrackingSeparator` to place them over their panes. AppKit configures these four itself.
- The window is no longer sized to its content. Its minimum content size is the content pane's fitting size plus nothing for the side panes, so the window can always shrink until AppKit collapses them; its opening size is `Ui.window`'s, or 900 by 600 points.
- A list in the sidebar with `style: Automatic` is drawn as a source list, because AppKit resolves the automatic style from the view hierarchy. Without the `style` prop from "Add columns and a header to lists" a sidebar list keeps the inset style (`host/Lists.swift:81`).
- AppKit loads a split view item's view lazily; the engine has already built the nodes, so the host hands each controller its view when it makes the item.

The engine draws all three panes whether or not they show; a collapsed pane costs its nodes and no layout.

Everything runs on the main thread, including the key-value observation of `isCollapsed`, which AppKit delivers there. `NSSplitViewController`, `NSSplitViewItem` and `NSViewController` join AppKit's entries in `host/interfaces.json`, beside the `NSSplitView` that `Ui.split` added, with whatever else the build's audit names.

## Modelling

Quint. This issue adds `models/window_panes.qnt`. It is a different machine from `models/split_panes.qnt`: a split's collapse is the app's, and a side pane's state is AppKit's, with three writers: the user, a window resize and a saved state.

- State: for the sidebar and the inspector, `shown` and `heard`, the state the engine was last told; `windowWidth`; `generation`, the engine instance, which a reload replaces.
- Actions: `togglePane` (toolbar, menu or a drag of the edge), `narrowWindow`, `widenWindow`, `restoreSaved`, `reloadEngine`, and `tell`, where the host sends `change`.
- Invariants: `invHeardIsShown`, once the host's events are delivered the engine has heard each pane's real state, on a fresh engine too; `invOneEventPerChange`; `invContentAlwaysShown`; `invHostNeverWrites`, no engine turn changes a pane's state.
- Witness runs: `narrowCollapsesThenWidenRestoresTest`, `toggleWhileNarrowOverlaysTest`, and `reloadKeepsPaneStateTest`, where a reload mounts a new engine (`host/App.swift:70-85`) whose `opening` says `Shown` while the pane is collapsed, and the host tells it.

Its host test is `host/tests/WindowPanesModelTests.swift`. It replays the model's traces against the real split view controller in an offscreen window, setting `isCollapsed` on its items and resizing the window, restates the three witness runs, and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `pane-words`: `PaneState` and the three roles to their words and back. The groups Contacts shows in its sidebar are that app's logic, and their suite is written by "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar".

## Tests

`(toggle-pane sidebar)` and `(toggle-pane inspector)` do what the menu items do; `(expect-pane sidebar shown)` reads the state. The dump shows `(panes :sidebar shown :inspector none …)`. Specs in `tests/apps/windows`, a fixture whose root is `Ui.panes` with both side panes, collapse the sidebar, expect the text its `on_change` writes, narrow the window with `(window-size 500 600)` to see AppKit collapse it, and reload the engine with a pane collapsed. A second fixture screen puts `Ui.panes` below the root and expects the failure. Contacts' spec of its sidebar is written by "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar". A spec run starts from `opening` and never from saved state.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `panes`, `PanesProps`, `SidePaneProps` and `PaneState`, with the rules that `Ui.panes` must be the window's root element, that the window is then sized by the user and no longer by its content, that a pane's state is the user's and AppKit's and the app only hears it, and that AppKit collapses the sidebar on a narrow window.
- `docs/windows.adoc`, "Lay out a window in panes" (how-to) gains "Add a sidebar" and "Add an inspector".
- `docs/architecture-views.adoc`, "Layout" (explanation): window sizing with and without panes, the host's first view controllers, and why a pane's state is never written by the engine. "The vocabulary on the wire" (reference) gains the element and its roles.
- `docs/specs.adoc` (reference): the steps.
- Release note: "`Ui.panes` gives a window a sidebar and an inspector."

## Examples

Home: Contacts (`examples/contacts`), in a change this issue does not make. The feature is covered in the fixture `tests/apps/windows`, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", where the address book takes the shape of the system's Contacts: a sidebar of groups, the list of the chosen group, and the card, with the sidebar collapsing from the toolbar and the View menu. This issue adds nothing to Contacts. A reader of that code learns how the sidebar's selection becomes the list's query, and what `on_change` is and is not for. `README.md` gains nothing.

No example has an inspector. That case ships in `tests/apps/windows` only.

## Open questions

- Should an app be able to collapse a pane itself, say from a button in its content? I recommend no for now: the toolbar item and the menu item are where a Mac user looks. If it is needed later it is an effect, `Ui.toggle_pane!`, that asks AppKit, never a controlled signal.
- Should the content-list item (`init(contentListWithViewController:)`, the middle column of Mail) be a fourth role? I recommend leaving it out until an example needs three columns; a `Ui.split` inside the content covers it without the system's behaviour for that column.

## References

- roc-native-windows `platform/Dashboard.roc:172-204`, `docs/guide-shells-and-grids.adoc` (the adaptive shell and breakpoints).
- https://developer.apple.com/documentation/appkit/nssplitviewcontroller
- https://developer.apple.com/documentation/appkit/nssplitviewitem
- https://developer.apple.com/documentation/appkit/nstableview/style-swift.enum/automatic
