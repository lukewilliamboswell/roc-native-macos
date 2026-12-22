---
title: Show a status item with a menu in the menu bar
area: desktop
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Give each element kind one file for its view, attributes and events"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Grants.roc, platform/GrantHost.roc, host/app/Grants.swift, host/elements/StatusItemKind.swift, host/elements/StatusItemMenus.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/grants.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, models/status_items.qnt, host/tests/StatusItemsModelTests.swift, examples/stopwatch]
---

An app can place an item in the right side of the macOS menu bar, showing a monochrome template icon and optional short title driven by signals, and either opening a menu or handling a click. Today the host builds only the main window and application menu (`host/app/App.swift`) and rejects unknown elements (`host/elements/`).

## Proposed API

Added to `Ui`.

```roc
	## What a status item draws: an SF Symbol, or an image from `assets/`
	## drawn as a template image so the menu bar tints it for light and dark.
	StatusIcon : [Symbol(Str), Asset(Str)]

	## A status item. `title` sits beside the icon (kept short; menu bar
	## space is bounded). `tooltip` shows on hover and names the item to
	## VoiceOver. `key` (1 to 64 UTF-8 bytes, distinct among mounted status
	## items) lets macOS remember the item's user-dragged position.
	StatusItemProps(ctx) := {
		icon : Signal(ctx, StatusIcon),
		title : Signal(ctx, Str) ?? Engine.const(""),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
		key : Str ?? "main",
	}

	## What a click on the item does: open a menu of these items, or
	## run a press handler.
	StatusItemContent(ctx) : [
		Menu(List(Elem(ctx))),
		Press(HandlerOf(ctx, Engine.Click)),
	]

	## An item in the menu bar for as long as this element is mounted.
	## Takes no space in the window. Requires `Grants.status_item`.
	status_item : StatusItemProps(ctx), StatusItemContent(ctx) -> Elem(ctx)
```

In `platform/Grants.roc`:

```roc
	## Allow mounting `Ui.status_item` entries in the macOS menu bar.
	status_item : Grant
```

```roc
Ui.status_item(
	{
		icon: Engine.const(Symbol("stopwatch")),
		title: cells.elapsed_ms.signal().map(Clock.short),
		tooltip: Engine.const("Stopwatch"),
	},
	Menu([Ui.menu_action(start_stop), Ui.menu_action(lap), Ui.menu_separator(), Ui.menu_action(reset)]),
)
```

Menu items reuse the builders from "Declare an app's commands and menus with Ui.menu_bar" (`Ui.menu_action`, `Ui.menu_toggle`, nested `Ui.menu`, `Ui.menu_separator`), so one `Ui.Command` value can drive a window button, the menu bar, and a status item menu.

Unlike Windows (`tray: Tray({ ... })` on `Ui.window`), a macOS status item belongs to the app as an element of its own (`Ui.status_item`), `Menu` opens natively through AppKit without reporting separate pointer clicks, and `AppIcon` is omitted because macOS menu bar items draw monochrome template images rather than full-colour app icons.

## Host work

`StatusItemKind` (`host/elements/StatusItemKind.swift`, `@MainActor`, conforming to `ElementKind` for `"ui-status-item"`) manages viewless status-item nodes (`make(_ n: Node) -> NSView?` returns `nil`, taking zero layout room).

At mount (`make`), `StatusItemKind`:

- Checks `Grants.has(.statusItem)`, calling `fatal("Ui.status_item requires Grants.status_item in grants")` if missing (matching `Grants.files` on `ui-file-button`).
- Validates `key` is 1..64 UTF-8 bytes without control characters or newlines and is not already mounted by another live `ui-status-item` node (calling `fatal` naming the duplicate or invalid key).
- Requests an `NSStatusItem` via `StatusItems` (a value/coordinator layer behind a `StatusBar` protocol so `host/tests/StatusItemsModelTests.swift` runs without touching the live menu bar) calling `NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)` and retaining the `NSStatusItem` on the entry for the node's lifetime.

Attribute updates apply on `@MainActor`:

- `icon`: `symbol:<name>` loads `NSImage(systemSymbolName:accessibilityDescription:)` with `isTemplate = true` (calling `fatal("unknown status item symbol \(name)")` if `nil`); `asset:<name>` loads from `assets/` with `isTemplate = true` (calling `fatal` naming the missing asset, matching `Picture`).
- `title`: normalizes `\r` and `\n` to spaces and caps display text at 128 UTF-8 bytes (truncating cleanly at a scalar boundary if exceeded) before assigning `button.title`.
- `tooltip`: sets `button.toolTip` and VoiceOver accessibility label.
- `key`: sets `statusItem.autosaveName = key`.

With `Menu`, child elements build an `NSMenu` using `StatusItemMenus.swift` (sharing the menu-item builder helpers from `host/app/Menus.swift`) and assign `statusItem.menu`. With `Press`, `statusItem.menu` is `nil` and the button's `target`/`action` dispatch a `"click"` turn on `@MainActor` through `TurnQueue.send` (looking up the `Node` via `StatusItems` rather than `byView`, since `make` returns `nil`).

Because AppKit runs a nested tracking loop while an `NSMenu` is open—and `TurnQueue` can still run turns from timers or async answers during tracking—removing a `ui-status-item` node must first call `menu.cancelTracking()`, clear `statusItem.menu = nil` and button `target`/`action`, and call `NSStatusBar.system.removeStatusItem(item)` so no late AppKit event targets a removed node. `teardownEffects` and `AppDelegate.reload()` call `StatusItems.removeAll()`.

`host/interfaces.json` adds AppKit `NSStatusBar` (and `NSStatusItem` / `NSStatusBarButton` if named by `nm -u` audit) with Apple doc provenance. No `Info.plist` key or entitlement is needed.

## Modelling

Quint: `models/status_items.qnt` models `ui-status-item` ownership, menu tracking, and `TurnQueue` re-entrancy.

- State: `nodes` (mounted `ui-status-item` nodes with keys), `items` (active `NSStatusItem` entries mapped to nodes), `tracking` (optional item whose menu is open), `generation`, `events` (dispatched menu choices or presses with node and generation).
- Actions matching `StatusItems` transitions: `mount(node, key)`, `unmount(node)`, `openMenu(item)`, `choose(item, entry)`, `closeMenu`, `press(item)`, `reload`, `teardown`.
- Invariants: `invBijectionNodesAndItems` (1:1 correspondence while mounted), `invUniqueKeys`, `invEventsOnlyToLiveNodeInCurrentGen`, `invOpenMenuItemExists`, `invTeardownRemovesAllItems`.
- Witness runs: `unmountWhileMenuOpenTest` (menu tracking cancels and late choice delivers nothing), `reloadWhileMenuOpenTest`, `duplicateKeyTest`, `remountSameKeyTest`.

`host/tests/StatusItemsModelTests.swift` replays Quint-generated traces, restates the witnesses, and runs a seeded walk over a recording `StatusBar` double. Replay-only: all menu tracking and turns run on `@MainActor`.

roc-star: none for `platform/Ui.roc` (`status_item` maps four props to element attributes; `expect`s in `platform/Ui.roc` cover attribute serialization). Stopwatch's `logic/Clock.roc` adds `Clock.short`, and `examples/stopwatch/tests/star/correctness.roc` verifies that `Clock.short` is at most 8 bytes for any duration, parses back to the elapsed seconds, and is monotonic (fixed <= 8 byte output, no `perf.roc` workload needed).

## Tests

Spec steps and locators in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, `host/driver/Spec.swift`, and `host/driver/Dump.swift`:

- `(status-item)` or `(status-item "key")` locates a status item; `(expect-text (status-item) "0:42")` checks its title; `(click (status-item))` triggers a `Press` handler.
- `(menu (status-item) "Lap")` chooses an item from its menu.
- `(expect-dump ...)` lists each status item after windows with its icon, title, tooltip, and menu.

Stopwatch specs cover starting the timer from the status menu, advancing the clock and verifying the status title, taking a lap from the menu, and unmounting the status item while its menu is open. `tests/apps/grants` checks that mounting `Ui.status_item` without `Grants.status_item` fails with a one-sentence fatal error.

## Documentation

- `docs/ui.adoc`, "Builders" and "The menu bar" (reference): document `Ui.status_item`, `StatusItemProps`, `StatusItemContent`, `StatusIcon` (template tinting), lifecycle tied to mount, unique `key` requirement, and `Grants.status_item`.
- `docs/desktop.adoc`, "Show state in the menu bar" (how-to): wire a signal-driven title and shared `Ui.Command` menu items using Stopwatch, noting why menu bar titles should stay compact.
- `docs/grants.adoc`: add `Grants.status_item`.
- `docs/specs.adoc`, "Locators", "Steps", and "Dumps": document `(status-item)`, `(menu (status-item) ...)`, and dump format.
- `docs/architecture-views.adoc`, "The vocabulary on the wire": document `StatusItemKind`, attributes, events, `NSStatusItem` ownership, and menu-tracking cancellation.
- `docs/search-config.tsv`: add `Ui.status_item` and `Grants.status_item`.

Release notes: "`Ui.status_item` puts an item with a menu or press handler in the menu bar behind `Grants.status_item`."

## Examples

Stopwatch (`examples/stopwatch`) shows elapsed time beside a `stopwatch` SF Symbol in the menu bar, reusing the same `Ui.Command` values (`Start`/`Stop`, `Lap`, `Reset`) used by its window controls. Comments show how to omit the title for an icon-only item. Stopwatch's `README.md` adds a link to the how-to.

## Decisions

- **Omit click reporting when `StatusItemContent` is `Menu(...)`**: AppKit opens an assigned `NSMenu` directly on mouse-down before an application handler runs; apps needing click-only behavior use `Press(...)`.
- **Keep `Grants.status_item`**: Requiring `Grants.status_item` keeps capability declarations explicit in `grants` and consistent with `Grants.tray` on Windows.

## Performance

- **What can grow:** Menu entries, status items and how often a signal changes a title. A title change must not depend on the menu's size, and a mounted item that nothing changes costs nothing.
- **Record:** Stopwatch's status item specs, and a scenario in `bench/app` with menus of 8, 64 and 512 entries, ticking a title and toggling one entry.
- **Expected cost:** A tick that changes the title is 1 turn and 1 attribute command. A tick whose formatted title is the same sends nothing. It builds no menu item, loads no image and runs no window layout. A menu change touches the entries that changed. No timer of the host's own.
- **Look for:** Rebuilding the whole `NSMenu` for one change, loading the symbol or asset again on each update, sending the unchanged title on every clock tick, and work on the window's page caused by a menu bar change.
- **Queries:** `turns`, `syncs` (`attr-apply`, `layout-pass`, `command-bytes`) and `allocations`. No count records menu items built, so add one to `sync_work`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/Grants.roc` expose `StatusIcon`, `StatusItemProps`, `StatusItemContent`, `status_item`, and `Grants.status_item`.
- [ ] `host/elements/StatusItemKind.swift` and `host/elements/StatusItemMenus.swift` implement `ElementKind` for `"ui-status-item"`, enforce `Grants.has(.statusItem)` and unique `key` (1..64 bytes), cap `title` at 128 UTF-8 bytes, stop via `fatal` on missing assets or unknown SF Symbols, retain/remove `NSStatusItem` on mount/unmount/reload/teardown, cancel open menu tracking before removal, and dispatch `Press` / menu selections through `TurnQueue.send`.
- [ ] `host/interfaces.json` adds `NSStatusBar` (and any `nm -u`-reported status-item symbols) with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/status_items.qnt` (all 5 invariants and 4 witnesses) and `host/tests/StatusItemsModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `platform/Ui.roc` `expect`s, `examples/stopwatch/tests/star/correctness.roc`, Stopwatch specs, and missing-grant fatal check pass.
- [ ] `docs/ui.adoc`, `docs/desktop.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-views.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Tray.roc`, `roc-native-windows/host/src/tray.rs`, `roc-native-windows/host/crates/host-desktop/src/tray_replay.rs`.
- https://developer.apple.com/documentation/appkit/nsstatusitem
- https://developer.apple.com/documentation/appkit/nsstatusbar/statusitem(withlength:)
- https://developer.apple.com/documentation/appkit/nsstatusitem/autosavename-swift.property
