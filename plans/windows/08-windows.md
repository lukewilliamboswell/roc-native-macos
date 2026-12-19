---
title: Open several windows over one store with Ui.windows
area: windows
kind: feature
size: L
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Let a window hear its close request, and hold quit while work is unsaved", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Host.swift, host/Views.swift, host/Keys.swift, host/Hover.swift, host/Files.swift, host/Bench.swift, host/Drawing.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, models/window_ownership.qnt, tests/apps/windows, examples/contacts]
---

An app can show several independent windows that share one store: a document in each, or a main window and an inspector. The app keeps the list of open windows in a cell, and each row of that list is a window. Today there is one window, made in `applicationDidFinishLaunching` (`host/App.swift:24-28`) and handed to the one `Host`, which owns the engine and the single node tree shown in that window (`host/Host.swift:22-27`, `:75-131`). An app has no way to open a second one.

## Proposed API

```roc
## Independent windows over one store. Each child is a `Ui.window`, an
## `Engine.each` or `Engine.when` that yields them, or an element that
## belongs to the app and has no view, such as a menu bar.
windows : List(Elem(ctx)) -> Elem(ctx)

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	on_activate : [IgnoreActivate, Handle(HandlerOf(ctx, {}))] ?? IgnoreActivate,
}
```

```roc
view = ||
	Ui.windows([
		app_menus(),
		Engine.each(
			cells.open.signal(),
			|document| document.id,
			|row|
				Ui.window(
					{
						title: row.item().map(|document| Title(document.name)),
						close: Handle(Engine.handle_by(row.item(), |document, {}| closed(document.id))),
						on_activate: Handle(Engine.handle_by(row.item(), |document, {}| [cells.front.set(document.id)])),
					},
					editor(row),
				),
		),
	])
```

`Ui.windows` keeps the rules of roc-native-windows (`docs/ui.adoc:42-47`, `host/src/surfaces.rs:551-637`) and adds the third of these:

- `Ui.windows` is the app's single outermost element, and an app uses it from mount or never. Changing between it and a lone `Ui.window` while running is a fatal error.
- It holds `Ui.window` declarations, at least one at mount, and a `Ui.window` never nests inside window content.
- Its other children are elements with no view that belong to the app and outlive any one window: the menu bar of "Declare an app's commands and menus with Ui.menu_bar", the Dock tile, a status item. Anything with a view outside a `Ui.window` is a fatal error.
- Each declared window takes `close: Handle(handler)`. The handler runs when the user asks to close the window, and the app accepts by removing the declaration. Removing the last one ends the app once the turn settles.

`windows` takes a list where Windows takes one element (roc-native-windows `platform/Ui.roc:709-711`), so that app-level elements have a place beside the windows. A menu bar there is the app's, shown whichever window is main; whether a window's own menu bar replaces it while that window is main is for the menu bar issue to say.

`on_activate` is new. It runs when the window becomes the app's main window, and the app keeps the answer in a cell, so a command's `enabled` signal or a shared inspector can follow the main window. Windows has no such prop.

`startup.position: SystemPosition` centres the first window and cascades each later one from the main window, as a new document window does on macOS.

## Host work

`Ui.windows` is an `Engine.element("ui-windows", [], children)` with no view. Each `ui-window` under it gets an `NSWindow` when it is mounted and loses it when it is removed. There is still one engine and one node tree, and every command, event and effect works as today. What changes is where views go: a node's views belong to the window of the nearest `ui-window` above it.

The host's state divides in two. One of each stays per engine: `nodes`, `refs`, `templates`, `timers`, `flights`, `files`, `work`, `ports`, `audio`, `byView`, `dirty`, `queued` and `applying` (`host/Host.swift:23-45`). A window has its own `NSWindow`, content view with its tracking area, page, document, top stack, `flexible` and `relayout` flags, hover chain and sheets (`host/Host.swift:24`, `:46-48`, `:62-73`). This issue states that requirement and leaves the design of the split to the host refactor.

These places assume one window today and need the window a node is in:

| Where | Today | With several windows |
|---|---|---|
| `host/App.swift:24-55` | makes and shows one window at launch | a window is made when a `ui-window` mounts; an app with no `Ui.window` gets one for the root |
| `host/App.swift:62-63` | refits the window when its screen changes | refits the window that moved, or all of them when the screens change |
| `host/App.swift:65` | closing the window ends the app | removing the last `ui-window` ends the app |
| `host/App.swift:76-85` | reload mounts a fresh engine in the same window | reload closes every window; the fresh mount opens its own, applying `startup` and remembered frames |
| `host/Host.swift:146-149`, `host/Keys.swift:140-141` | keys come from `self.window` and its first responder | from whichever of the host's windows is key |
| `host/Keys.swift:178-180` | a `Ui.shortcut` hears a key anywhere | only in the window that holds it |
| `host/Host.swift:387` | focus goes through the one window | through the target view's window |
| `host/Hover.swift:45-53` | one hover chain | a chain a window; leaving one window ends its chain |
| `host/Files.swift:387`, `:428` | panels attach to the one window | to the window of the button that asked |
| `host/Views.swift:860-932` | `windowRoom`, `refit` and `sync` size the one window | each window with a dirty node is laid out and sized on its own screen; a window with none is not measured |
| `host/Bench.swift:88-90`, `:136` | the bench panel sits over the window | over the first window |

`sync` already groups dirty nodes by their nearest element with a view (`host/Views.swift:889-907`). It adds one step: finding each owner's window. Measuring a window rebuilds a constraint solver over all of its views (`host/Views.swift:879-882`), so a turn that touches one window must not measure the others.

Each window gets a small integer id when it is made, kept for its life and never reused in a run. The dump, the spec's `(window)` step and the layout-pass records of "Record layout passes, effects and worker jobs in a capture" name a window by it.

A new window is ordered front and made key, and the first declared at launch is main. The window delegate's `windowDidBecomeMain(_:)` dispatches `activate` at the window's node. A window's `close-request` goes to that window's node, as "Let a window hear its close request, and hold quit while work is unsaved" defines; a held quit goes to the main window's handler.

A declaration with no close handler, an element with a view directly under `ui-windows`, a nested window and a change of mode are each a fatal error in one sentence, as on Windows (`host/src/surfaces.rs:559-626`, `:682-689`).

Everything runs on the main thread. No new symbols are expected in `host/interfaces.json`.

The Window menu, which AppKit fills with an app's windows once `NSApp.windowsMenu` is set, belongs to the menu bar work.

## Modelling

Quint. `models/window_ownership.qnt` widens from one window to a set of up to three, following the model of the same name in roc-native-windows (`roc-native-windows/models/window_ownership.qnt`, with `mountTopWindow`, `drainCloseAccept` and `invLastWindowClosesApp`). The new state is the mode (no `Ui.window`, one `Ui.window`, or `Ui.windows`), the set of mounted windows with a generation for each `NSWindow`, and which window is main. The new actions are `mountWindow` and `unmountWindow` inside a turn, `windowDidBecomeMain`, `dispatchActivate` and `reload`; the close, quit, sheet and alert actions the model already has now take a window. It checks, beside the invariants it has:

- `invModeNeverChanges`: an app that mounted with `Ui.windows` never has a window outside it, and the reverse;
- `invLastWindowEndsApp`: when no turn is pending, the app has exited exactly when no window is mounted;
- `invMainIsLive`: the main window is a mounted one whenever any is mounted;
- `invEventsReachLiveWindowsOnly`: a close request, an `activate` or a `new-tab` queued for a window that the same turn removed is dropped, matched by generation;
- `invSheetsFollowOwner`: removing a window removes its sheets and alerts first;
- `invOnlyDirtyWindowsMeasured`: `sync` measures a window only when one of its nodes changed.

The witness runs are `twoWindowsDeclineThenAcceptTest`, `closingLastWindowEndsAppTest`, `windowRemovedWithCloseQueuedTest`, `heldQuitGoesToMainWindowTest`, `windowOpensDuringCloseTurnTest` and `reloadReopensDeclaredWindowsTest`. `host/tests/WindowOwnershipModelTests.swift` gains the new actions and witness cases, driving the host's window table with stand-ins for `NSWindow`, which needs the table's decisions to be separable from AppKit. Replay only: every transition is on the main thread.

roc-star. `Ui.windows` is one element with no logic, covered by an `expect` in `platform/Ui.roc`. The logic is the app's list of open windows, so Contacts (`examples/contacts`) has it in its `logic/` package as a machine: the events are Open, Close, Activate, New and Delete, and the state is the book, the open card windows in order and the front one. `examples/contacts/tests/star/correctness.roc` gains a search of it with `Model.explore_exact_target` and longer walks with `Model.walk_target`. Its rules are that a contact's card is open in at most one window, that the front window is an open one whenever any is open, that deleting a contact closes its card, and that every card window is sometimes closed. `examples/contacts/tests/star/perf.roc` gains opening a card with 1 to 64 windows open, `max_growth: Linear`.

## Tests

Spec changes, following the Windows runner (roc-native-windows `docs/spec-runner.adoc:237-259`):

- a new locator `(window "Title")` finds a window by its title and scopes a step: `(click (within (window "Grace Hopper") (button "Delete")))`. Unscoped locators keep searching the whole tree, and still need exactly one match;
- `(close-window LOC)` asks a named window to close, and `(activate-window LOC)` makes it main, which a driven window never becomes by itself (`host/App.swift:43-47`);
- `(expect-dump …)` stays the dump of the only window and fails when there are several; `(expect-tree (window "Title") (window …))` dumps a named one;
- `(window)` prints every window's number.

Every driven window is on the spec's one virtual screen (`host/Spec.swift:12-18`), and none is shown, so the gate needs no window server focus.

Contacts has specs that open two cards, edit each by its window's title, close one, and close the last window with `(expect-exit)`. The fixture app `tests/apps/windows` covers the fatal errors: a declaration with no close handler, a nested window, and a `Ui.windows` that is not outermost.

## Documentation

- `docs/ui.adoc`, a new "Several windows" section after "The window" (reference): `Ui.windows` and its rules; which elements may sit beside the windows; that a window opens when its declaration is mounted and closes when it is removed; that each needs `close: Handle`; `on_activate`; where a new window appears; that the last window ends the app; that a shortcut is heard only in its own window.
- `docs/windows.adoc` (how-to): a new section, "Open a window for each item", that walks through Contacts' list of open cards in the store, `Ui.windows` over `Engine.each`, the close handler that removes a row, and `on_activate`.
- `docs/architecture.adoc`, "How it fits together" (explanation): one engine and one tree shown in several windows, with a Mermaid diagram of the tree, its `ui-window` nodes and the `NSWindow` each owns. `docs/architecture-views.adoc`, "Layout" and "Keys": which state is per window. `docs/architecture.adoc`, "Boot and lifecycle": when windows are made, and what a reload does to them.
- `docs/specs.adoc`, "Locators", "Steps", "Expectations" and "Dumps" (reference): the locator, the two steps and the dump of a named window.
- Release notes: "`Ui.windows` opens several windows over one store."

## Examples

Contacts (`examples/contacts`) takes this, once "Polish contacts into an address book" has given it a card to open. Double-clicking a person, or Open in New Window, shows their card in a window of its own, titled with their name, as Contacts on macOS does. A card that is already open comes to the front, and deleting a person closes their card.

A reader of the new code learns that windows are rows: the store holds the list of open cards, `Ui.windows` maps each to a `Ui.window`, and opening or closing a window is adding or removing a row. The comments say why the close handler removes the row and never closes anything itself, and what to change for an app whose windows are documents. Contacts' `README.md` links to "Open a window for each item".

## Open questions

- A Mac app often stays open with no windows and reopens one when its Dock icon is clicked. Here the last close ends the app, as on Windows and as today (`host/App.swift:65`). I recommend keeping that for this issue and adding a prop on `Ui.windows` later for apps that stay open, together with the Dock icon's reopen event. The app-level children of `Ui.windows` already outlive every window, so a menu bar or status item there needs nothing more to survive the last close.
- A window's identity does not survive a reload, because the fresh engine mounts new nodes. I recommend accepting that windows reopen at their starting or remembered places; reload is a development tool.

## References

- roc-native-windows: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc:709-711`, `host/src/surfaces.rs:403-637`, `host/src/window/mod.rs:1258-1289`, `examples/files/src/main.roc:148-222`.
- https://developer.apple.com/documentation/appkit/nswindow/cascadetopleft(from:)
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidbecomemain(_:)
- https://developer.apple.com/documentation/appkit/nsapplication/mainwindow
- https://developer.apple.com/documentation/appkit/nsapplication/windowsmenu
- https://developer.apple.com/documentation/appkit/nswindow/makekeyandorderfront(_:)
