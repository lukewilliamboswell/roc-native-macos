---
title: Show a status item with a menu in the menu bar
area: desktop
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/StatusItem.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, models/status_items.qnt, host/tests/, examples/stopwatch, docs/desktop.adoc, docs/index.adoc]
---

An app can put an item in the right of the menu bar, with an icon or a short title that follows its state, and a menu that opens when it is clicked. Today the host makes one window and an application menu holding Reload and Quit, and nothing else (`host/App.swift:23-28`, `host/App.swift:130-139`), and an element the host does not know is a fatal error (`host/Views.swift:291-292`).

## Proposed API

Added to `Ui`.

```roc
	## What a status item draws: an SF Symbol, or an image from the
	## app's `assets/` drawn as a template, so the menu bar tints it for
	## light and dark.
	StatusIcon : [Symbol(Str), Asset(Str)]

	## A status item. `title` sits beside the icon and is usually empty.
	## `tooltip` shows on hover and names the item to VoiceOver. `key`
	## tells this item from the app's others, so macOS remembers where
	## the user dragged each one.
	StatusItemProps(ctx) := {
		icon : Signal(ctx, StatusIcon),
		title : Signal(ctx, Str) ?? Engine.const(""),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
		key : Str ?? "main",
	}

	## What a click on the item does: open a menu of these items, or
	## run a handler.
	StatusItemContent(ctx) : [
		Menu(List(Elem(ctx))),
		Press(HandlerOf(ctx, Engine.Click)),
	]

	## An item in the menu bar for as long as this element is mounted.
	## It takes no room in the window. Requires `Grants.status_item`.
	status_item : StatusItemProps(ctx), StatusItemContent(ctx) -> Elem(ctx)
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

The menu's items are the elements "Declare an app's commands and menus with Ui.menu_bar" defines: `Ui.menu_action`, `Ui.menu_toggle`, a nested `Ui.menu` and `Ui.menu_separator`. A status item's menu is built from the same items as the menu bar's, and one `Ui.Command` value can sit in both.

Windows attaches the tray to the window (`tray: Tray({ … })` on `Ui.window`) and reports four pointer events, leaving the app to open the menu. Here the item is an element of its own and the click is not reported when there is a menu. A status item belongs to the app, and on macOS a click on it opens its menu: AppKit does that itself once the item has one. The content is one tag, so an item cannot have both a menu and a press handler, which AppKit would not honour anyway.

Windows' `icon: AppIcon` is dropped. A full-colour app icon is the wrong thing in the macOS menu bar, which draws monochrome template images.

## Host work

The element is `ui-status-item`. In the view tree it is a hidden `NSView` that takes no room, as `ui-shortcut` is (`host/Views.swift:262-265`). Beside it a new `host/StatusItem.swift` holds an `NSStatusItem` from `NSStatusBar.system.statusItem(withLength:)` with variable length, for as long as the node lives; the status bar does not retain the item, so the node must. Removing the node calls `removeStatusItem`, after `cancelTracking()` on its menu when that menu is open. Teardown and reload remove every item. Which node owns which item is kept in a value type, `StatusItems`, with the status bar behind a protocol, so a host test can drive it. Two mounted items with the same `key` stop the app with an error naming the key.

Attributes set the item's `button`: `symbol` or `asset` for the image, with `isTemplate` set, then `title` and `tooltip`. `key` becomes `autosaveName`. An asset name that is not in `assets/` stops the app with an error naming it, as `asset_image` does.

With `Menu`, the element's children are the menu bar issue's item elements, and the host builds an `NSMenu` from them with that issue's code (`host/Menus.swift`) and assigns it to `statusItem.menu`. An item's handler runs as a turn on the main thread, like any click. With `Press`, the button's target and action deliver a `click` event at the node.

Everything runs on the main thread. `host/interfaces.json` gains the AppKit class `NSStatusBar`, and `NSStatusItem` if the audit names it. No new library.

The bundle declares nothing and the user is asked nothing. The user can hold Command and drag the item to reorder it.

Closing the window still quits the app (`host/App.swift:65`), which removes the item. Keeping the app and its item alive with the window off screen is "Hide a window without closing it, and show it again", and an app with no Dock icon is "Build menu bar apps that have no Dock icon".

## Modelling

Quint: `models/status_items.qnt` covers the items in the menu bar against the nodes that own them. A menu stays open while turns run, because an effect's answer hops to the main queue and that queue is served during menu tracking, so a turn can remove a node whose menu the user is looking at.

- State: `nodes`, the mounted `ui-status-item` nodes with their keys; `items`, the system's items with the node each belongs to; `tracking`, the item whose menu is open, or none; `generation`, the engine's; `events`, each choice or press with the node and generation it went to.
- Actions, named as `StatusItems`' transitions are: `mount(node, key)`, `unmount(node)`, `openMenu(item)`, `choose(item, entry)`, `closeMenu`, `press(item)`, `reload` and `teardown`.
- Invariants: every item has exactly one mounted node and every mounted node one item, so nothing is left in the menu bar; no two items share a key; a choice or press is delivered only to a node mounted in the current generation; the open menu's item always exists; after `teardown` there are no items.
- Witness runs: `unmountWhileMenuOpenTest`, the menu closes and the later choice delivers nothing; `reloadWhileMenuOpenTest`; `duplicateKeyTest`, the second mount is refused; `remountSameKeyTest`, an item removed and mounted again under its key is one item.

`host/tests/StatusItemsModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk, over a recording status bar.

The model is replay only: every transition is on the main thread. AppKit tracks a menu and sends its actions there, and a turn that runs while a menu is open runs there too.

roc-star: none for the platform. `Ui.status_item` maps four props to attributes and has no logic whose answer or cost depends on its input; `expect`s in `Ui.roc` cover the attribute words. The item's title is pure text, so Stopwatch's `Clock`, which "Polish stopwatch into a stopwatch and a timer" adds to `logic/`, gains `Clock.short`. `examples/stopwatch/tests/star/correctness.roc` gains: `Clock.short` of any elapsed time is at most 8 bytes, parses back to that time rounded down to the second, and never shortens as time grows by a second. It adds no workload: the text has a fixed bound.

## Tests

A spec really creates the item, since a status item needs no permission, and drives it without the pointer.

- `(status-item)` is a new locator, or `(status-item "key")` when there are several. `(expect-text (status-item) "0:42")` checks its title, and `(click (status-item))` runs a `Press` handler.
- `(menu (status-item) "Lap")` chooses an item of its menu: the menu bar issue's `menu` step, with the status item as the root of the path.
- A dump lists each status item after the window, with its symbol or asset, title, tooltip and menu.

A spec in Stopwatch starts the watch from the status menu, advances the clock and expects the title, and takes a lap from the menu. A second spec unmounts the item while its menu is open.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/ui.adoc`, "Builders" (reference): `status_item` in the table. A new section, "The menu bar", after "The window" (reference): the props, the two content tags, that the icon is a template image the menu bar tints, that the item lives exactly as long as its element is mounted, and that `key` must be distinct.
- `docs/desktop.adoc`, "Show state in the menu bar" (how-to): add an item whose title follows a signal and whose menu reuses the window's commands, with Stopwatch as the code. It walks through starting the watch, switching to another app and taking a lap from the menu bar, and says to keep the title short because the menu bar drops items when it runs out of room.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): the locator and the `menu` step's new root.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (explanation): the element, its attributes and its events, and who owns the `NSStatusItem`.

Release notes: "`Ui.status_item` puts an item with a menu in the menu bar, behind `Grants.status_item`."

## Examples

Stopwatch (`examples/stopwatch`) carries it. While a clock runs, its time shows in the menu bar beside a stopwatch symbol, so a person timing a task can work in another app and still see it. The item's menu has Start or Stop, Lap and Reset, the same `Ui.Command` values the window's buttons use.

A reader learns from the code how one command value serves a button, a menu bar item and a status menu, and how a status item's title is a signal like any other text. Comments say what to change for an icon with no title. Stopwatch's `README.md` gains one line that links to the how-to. Stopwatch's `logic/Clock` comes from "Polish stopwatch into a stopwatch and a timer", and whichever of the two issues lands second adds the item.

## Open questions

- Whether a click with a menu should also be reported, as Windows reports `Click` and `ContextMenu`. I recommend no: AppKit opens the menu before any handler could run, and an app that wants to act on a click uses `Press`.
- Whether the grant is needed. macOS asks the user nothing for a status item. I recommend keeping `Grants.status_item` for parity with `Grants.tray`; the decision belongs to "Add Grants and refuse services an app did not declare".

## References

- Windows: `platform/Tray.roc`, `host/src/tray.rs`, `host/crates/host-desktop/src/tray_replay.rs`, `docs/guide-desktop-integration.adoc` ("System tray icon and menu").
- https://developer.apple.com/documentation/appkit/nsstatusitem
- https://developer.apple.com/documentation/appkit/nsstatusbar/statusitem(withlength:) for the retention rule.
- https://developer.apple.com/documentation/appkit/nsstatusitem/autosavename-swift.property
