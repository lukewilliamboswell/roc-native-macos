---
title: Open several windows over one store with Ui.windows
area: windows
kind: feature
size: L
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Let a window hear its close request, and hold quit while work is unsaved", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Layout.swift, host/elements/WindowKind.swift (new), host/window/Keys.swift, host/window/Hover.swift, host/effects/Files.swift, host/driver/Bench.swift, host/drawing/Drawing.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/core/TurnQueue.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, docs/search-config.tsv, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift, tests/apps/windows/, examples/contacts/]
---

An app can open multiple independent windows over one store—for example, a main list window plus one window per open contact or document. Today `Host` creates one `WindowHost` at launch (`host/app/App.swift`), and `Ui.window` configures that single window.

## Proposed API

```roc
## Action when a window becomes the app's main window.
WindowActivate(ctx) : [IgnoreActivate, Handle(HandlerOf(ctx, {}))]

## Independent windows over one store. Each child is a `Ui.window`, an
## `Engine.each` or `Engine.when` yielding them, or an app-level viewless
## element such as `Ui.menu_bar` or `Ui.dock_tile`.
windows : List(Elem(ctx)) -> Elem(ctx)

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	on_activate : WindowActivate(ctx) ?? IgnoreActivate,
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

`Ui.windows` enforces the `roc-native-windows` invariants:

- `Ui.windows` must be the app's sole outermost element, chosen at mount; switching between `Ui.windows`, lone `Ui.window`, and a bare root while running stops with `fatal` (`invModeNeverChanges`).
- `Ui.windows` must mount at least one `Ui.window` at launch (`0` mounted windows at launch stops with `fatal`), and `Ui.window` cannot nest inside another `Ui.window` or `Ui.sheet`.
- Sibling children under `Ui.windows` may only be app-level viewless elements (`ui-menu-bar`, `ui-dock-tile`, `ui-status-item`); any view-bearing element directly under `ui-windows` stops with `fatal`.
- Every `Ui.window` under `Ui.windows` must declare `close: Handle(...)` (missing `close` stops with `fatal`). Closing accepts by removing that `Ui.window`; removing the last one terminates the app once the turn settles (`invLastWindowEndsApp`).

`on_activate` dispatches when a window becomes the app's main window (`windowDidBecomeMain(_:)`). `startup.position: SystemPosition` centres the first window and cascades each subsequent window from the main window (`NSWindow.cascadeTopLeft(from:)`).

## Host work

`Ui.windows` builds `Engine.element("ui-windows", [], children)`, handled alongside `ui-window` by `WindowKind` (`host/elements/WindowKind.swift`, registered in the `ElementKind` registry). Engine-wide state (`nodes`, `refs`, `templates`, `timers`, `flights`, `files`, `work`, `audio`, `byView`, `dirty`, `TurnQueue`, `keyMonitor`) stays on `Host`; per-window state (`NSWindow`, `ContentView`, `page`, `document`, `flexible`, `relayout`, `hovered`, `attachedSheets`, `windowRoom`) lives on `WindowHost` (`host/window/WindowHost.swift`), built per mounted `ui-window`.

Multi-window lifecycle, ID stability, and race rules on `@MainActor`:

- Window IDs, lifetime, and generations: every created `HostWindow` sets `window.isReleasedWhenClosed = false` immediately after construction so closing on unmount or `reload()` never double-releases under ARC. Each `WindowHost` receives a monotonic `windowID: UInt64` (starting at `1`, never reused across the process, even across `reload()`) and a `generation: UInt64` for validation.
- Launch and reload: when `ui-windows` is root, `AppDelegate` skips creating a default window before `start()`; `Host.start()` opens one `WindowHost` per mounted `ui-window`. On `reload()`, `Host.retire()` ends all attached sheets/alerts, clears `setFrameAutosaveName("")`, detaches `delegate = nil`, closes all open `WindowHost` windows, and releases frame-autosave name claims before mounting the fresh `Host`.
- Node-to-window resolution (`Host.window(of: Node) -> WindowHost?`): walks `node.parent` to the nearest `ui-window` (or `ui-sheet`), returning its `WindowHost` (falling back to `windows.first` for lone-window or bare-root apps, and returning `nil` for app-level viewless nodes).
- Window-scoped routing: `Host.keyMonitor` (`host/app/Host.swift` / `host/window/Keys.swift`) resolves `WindowHost` from `event.window`, and `hearInDocument` matches `Ui.shortcut` handlers belonging to that window's subtree only. `REF` focus, `Files` open/save panels, `Hover` chains (leaving one window clears its `hovered` chain), and `Bench` overlay attach to the node's `WindowHost`. `Host.sync` (`host/window/Layout.swift`) partitions `dirty` nodes by `Host.window(of:)` and measures only dirty windows (`invOnlyDirtyWindowsMeasured`).
- Delegate callbacks, per-window `edited` state, and multi-window dirty quit: aligned with `windows/03-close-request.md`, each `WindowHost` tracks its own `edited` attribute (`NSWindow.isDocumentEdited`) so clean windows never show a red edited dot when another window is dirty. Queued `close-request`, `activate`, and `new-tab` events store `(windowID, generation)` and drop silently if the `WindowHost` was unmounted before dispatch (`invEventsReachLiveWindowsOnly`). Unmounting a `ui-window` ends its sheets/alerts first (`invSheetsFollowOwner`), clears its `hovered` chain, sets `nsWindow.delegate = nil` before `nsWindow.close()` (preventing re-entrant delegate callbacks), and removes it from `Host.windows`. At `turnSettles`, if `Host.windows.isEmpty`, the host replies `NSApp.reply(toApplicationShouldTerminate: true)` when a `.terminateLater` quit is pending, or sets `forceQuit = true` and calls `NSApp.terminate(nil)`. On a guarded `⌘Q`, `applicationShouldTerminate(_:)` routes `close-request` to the first *edited* `WindowHost` with a close handler (preferring the main/key window if edited, otherwise the first edited window rather than blindly targeting a clean main window), returns `.terminateLater`, and completes with `NSApp.reply(toApplicationShouldTerminate:)` (`true` on `App.quit_now()` or last-window close, `false` on cancel or refusal).
- Screen refits: `applicationDidChangeScreenParameters` refits all live `WindowHost`s; `windowDidChangeScreen` refits the moved `WindowHost`.

No new symbols join `host/interfaces.json`.

## Modelling

Quint: `models/window_ownership.qnt` (`module window_ownership_rules` + `module window_ownership`, replay only on `@MainActor`) widens from 1 to `const MAX_WINDOWS = 3` windows (following `roc-native-windows/models/window_ownership.qnt`).

- State added: `mode` (`Bare`, `SingleWindow`, `MultiWindow`), mounted windows with `(windowID, generation, edited)`, `mainWindow`, `terminationPending`, and `dirtyWindows`.
- Actions added (`step = any { nondet ... }` for `--mbt`): `mountWindow`, `unmountWindow`, `windowDidBecomeMain`, `dispatchActivate`, `reload`, and window-parameterized `close`, `setWindowEdited`, `quit`, `replyToTerminate`, `sheet`, and `alert` actions.
- Invariants added (`allInvariants`):
  - `invModeNeverChanges`: `mode` fixed after initial mount.
  - `invLastWindowEndsApp`: at rest, exited iff mounted windows empty.
  - `invMainIsLive`: `mainWindow` is mounted whenever any window is mounted.
  - `invEventsReachLiveWindowsOnly`: queued `close-request`, `activate`, or `new-tab` for a stale `(windowID, generation)` is dropped.
  - `invSheetsFollowOwner`: removing a window ends its sheets and alerts first.
  - `invOnlyDirtyWindowsMeasured`: `sync` measures only windows with dirty nodes.
  - `invQuitRoutesToEditedWindow` & `invTerminateReplyBalanced` (carried from `windows/03`): guarded `⌘Q` targets an edited window even when a clean window is main, and every `.terminateLater` receives a matching `reply(toApplicationShouldTerminate:)`.
- Witnesses: `twoWindowsDeclineThenAcceptTest`, `closingLastWindowEndsAppTest`, `windowRemovedWithCloseQueuedTest`, `heldQuitGoesToEditedWindowTest` (clean main window skipped in favor of edited window, completing via `.terminateLater` + `reply`), `windowOpensDuringCloseTurnTest`, `reloadReopensDeclaredWindowsTest`.
- Host test: `host/tests/WindowOwnershipModelTests.swift` replays generated traces and all six witnesses against the `WindowHost` table with stand-in `NSWindow` objects.

roc-star: `Ui.windows` itself is a single container element covered by `expect`s in `platform/Ui.roc`. Contacts' open-cards state machine moves into `examples/contacts/logic/` (`Open`, `Close`, `Activate`, `New`, `Delete`): `examples/contacts/tests/star/correctness.roc` checks via `Model.explore_exact_target` and `Model.walk_target` that each contact has at most one open card window, `front` is open whenever any card is open, deleting a contact closes its card, and cards close cleanly; `examples/contacts/tests/star/perf.roc` measures opening a card across 1 to 64 open windows with `max_growth: Linear`.

## Tests

- `(window "Title")` locator (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`, `host/driver/Spec.swift`) scopes steps (`(click (within (window "Grace Hopper") (button "Delete")))`); unscoped locators search all windows and still require exactly 1 match.
- `(close-window LOC)` and `(activate-window LOC)` trigger `windowShouldClose` and `windowDidBecomeMain` on a targeted window.
- `(expect-dump ...)` passes only with 1 window (failing cleanly with > 1); `(expect-tree (window "Title") (window ...))` inspects any window; `(window)` prints every live window's monotonic `windowID`.
- Contacts (`examples/contacts`) specs open two cards, edit each by title, close one, and close the last window with `(expect-exit)`.
- `tests/apps/windows` tests fatal errors: `Ui.window` missing `close: Handle` inside `Ui.windows`, view-bearing child directly under `Ui.windows`, nested `Ui.window`, switching mode after mount, and 0 windows at mount.
- `platform/Ui.roc`: `##`-documented `expect`s for `Ui.windows`.

## Documentation

- `docs/ui.adoc`, new "Several windows" section after "The window" (reference): `Ui.windows`, permitted app-level siblings, mandatory `close: Handle`, `on_activate`, cascading placement, last-window exit, and window-scoped shortcuts. Add `windows` and `WindowActivate` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Open a window for each item", walking through Contacts' open-cards list, `Engine.each`, `close`, and `on_activate`.
- `docs/architecture.adoc` ("How it fits together" and "Boot and lifecycle") and `docs/architecture-views.adoc` ("Layout" and "Keys"): Mermaid diagram of one engine tree feeding multiple `WindowHost`s, per-window state split, and reload behavior.
- `docs/specs.adoc`, "Locators", "Steps", "Expectations", and "Dumps": `(window ...)`, `(close-window LOC)`, `(activate-window LOC)`, multi-window `expect-dump` error, and `(expect-tree (window ...))`.
- Release notes: "`Ui.windows` opens several windows over one store."

## Examples

Contacts (`examples/contacts`, after "Polish contacts into an address book") opens each contact card in its own `Ui.window` (bringing an already-open card to front and closing it if the contact is deleted), with comments explaining how open-window state lives in the store and why close handlers remove the row rather than calling AppKit directly. `examples/contacts/README.md` links to "Open a window for each item".

## Decisions

Closing the last window continues to end the app (`invLastWindowEndsApp`); keeping an app open with zero windows belongs to Dock-reopen and menu-bar-app work (`desktop/10`). Development reloads mount a fresh engine and assign fresh monotonic `windowID`s rather than preserving runtime IDs across reloads. Every created `HostWindow` sets `isReleasedWhenClosed = false` immediately after construction so closing never double-releases under ARC. Multi-window dirty quit stays aligned with `windows/03-close-request.md`: each `WindowHost` tracks per-window `edited` state, guarded `⌘Q` routes `close-request` to the first edited window rather than a clean main window, and `applicationShouldTerminate(_:)` uses `.terminateLater` + `NSApp.reply(toApplicationShouldTerminate:)`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `windows` and `WindowActivate` / `WindowProps.on_activate` with `##`-documented `expect`s.
- [ ] `host/elements/WindowKind.swift` and `Host`/`WindowHost` set `window.isReleasedWhenClosed = false` on every created `HostWindow`, manage `0..N` `WindowHost`s with monotonic non-reused `windowID`s, `(windowID, generation)` stale-event guards, per-window `edited` state and multi-window dirty quit aligned with `windows/03` (routing `⌘Q` to the first edited window, `.terminateLater` + `NSApp.reply(toApplicationShouldTerminate:)`), per-window `Keys`/`Hover`/`Files`/`REF`/dirty-only `sync`, `invSheetsFollowOwner` teardown, and `fatal` enforcement of mode/root/close-handler invariants.
- [ ] `models/window_ownership.qnt` passes `quint test` and `quint run --mbt` (all multi-window invariants and 6 witnesses); `host/tests/WindowOwnershipModelTests.swift` passes trace replay, witnesses, and seeded walk under plain, ASan, and TSan builds.
- [ ] `examples/contacts/tests/star/{correctness,perf}.roc` (`Linear`), multi-window spec locators/steps/dumps, Contacts specs, and `tests/apps/windows` error specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc`, `host/src/surfaces.rs`, `host/src/window/mod.rs`, `examples/files/src/main.roc`.
- `NSWindow.cascadeTopLeft(from:)`: https://developer.apple.com/documentation/appkit/nswindow/cascadetopleft(from:)
- `NSWindowDelegate.windowDidBecomeMain(_:)`: https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidbecomemain(_:)
- `NSApplication.mainWindow`: https://developer.apple.com/documentation/appkit/nsapplication/mainwindow
- `NSApplication.windowsMenu`: https://developer.apple.com/documentation/appkit/nsapplication/windowsmenu
- `NSWindow.makeKeyAndOrderFront(_:)`: https://developer.apple.com/documentation/appkit/nswindow/makekeyandorderfront(_:)
