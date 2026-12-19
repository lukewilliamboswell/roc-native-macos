---
title: Declare an app's commands and menus with Ui.menu_bar
area: menus
kind: feature
size: L
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Match a key against the focused element, the menu bar, then Ui.shortcut", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Menus.swift, host/Views.swift, host/Hover.swift, host/Host.swift, host/App.swift, host/Keys.swift, host/Script.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/menu_mirror.qnt (new), models/key_dispatch.qnt, host/tests/MenuMirrorModelTests.swift (new), tests/star/menus/ (new), tests/apps/menus, examples/starter, examples/todos, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/README.md, scripts/star.roc]
---

An app declares its commands once, each with a title, a handler, a key equivalent and an enabled signal, and puts them in the system menu bar: in the standard menus or in menus of its own. A title, a checkmark or an enabled state follows a signal, and `Engine.each` builds a menu whose items change, such as Open Recent. Today an app has no way to add a menu item: the bar is built by the host alone (`host/App.swift:130-139`), and `docs/ui.adoc:613` says menus are not built.

## Proposed API

```roc
## The key that runs a command from the menu bar: any chord `Ui.shortcut`
## takes, such as `Key(Ui.command("s"))`.
KeyEquivalent : [NoKey, Key(Engine.Chord)]

## A command: what it is called, what it does and when it can run. One
## value can sit in the menu bar, a context menu and a toolbar. `key` takes
## effect in the menu bar only.
Command(ctx) := {
	title : Signal(ctx, Str),
	on_run : Handler(ctx),
	key : KeyEquivalent ?? NoKey,
	icon : Icon ?? NoIcon,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

## A menu item that runs `command`.
menu_action : Command(ctx) -> Elem(ctx)

## A checkable menu item's state and handler.
MenuToggleProps(ctx) := {
	checked : Signal(ctx, Bool),
	on_toggle : HandlerOf(ctx, Bool),
	key : KeyEquivalent ?? NoKey,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

## A menu item titled `title` with a checkmark while `checked` is true;
## `on_toggle` receives the state the user asked for.
menu_toggle : Signal(ctx, Str), MenuToggleProps(ctx) -> Elem(ctx)

## A menu titled `title`: one of the app's own in the menu bar, or a
## submenu when it sits inside another menu.
menu : Signal(ctx, Str), List(Elem(ctx)) -> Elem(ctx)

## A line between two groups of items.
menu_separator : () -> Elem(ctx)

## The items an app adds to the standard menus. The host supplies each
## menu's standard items and places these among them.
MenuBarProps(ctx) := {
	app : List(Elem(ctx)) ?? [],
	file : List(Elem(ctx)) ?? [],
	edit : List(Elem(ctx)) ?? [],
	view : List(Elem(ctx)) ?? [],
	window : List(Elem(ctx)) ?? [],
	help : List(Elem(ctx)) ?? [],
}

## The app's menu bar: the standard menus with the app's items in them,
## and `menus`, the app's own, between View and Window. It has no view and
## can sit anywhere in the app's tree.
menu_bar : MenuBarProps(ctx), List(Elem(ctx)) -> Elem(ctx)
```

```roc
new_note : Ui.Command(_)
new_note = { title: "New Note", on_run: add_note, key: Key(Ui.command("n")) }

delete_note : Ui.Command(_)
delete_note = { title: "Delete Note", on_run: remove_selected, enabled: has_selection }

Ui.menu_bar(
	{
		file: [Ui.menu_action(new_note)],
		view: [Ui.menu_toggle("Show Archived", { checked: showing_archived, on_toggle: set_showing_archived })],
	},
	[Ui.menu("Note", [Ui.menu_action(delete_note), Ui.menu_separator(), Ui.menu("Move To", folder_items)])],
)
```

One declaration of a command is the right model here, as a plain value. `new_note` above is a record, so the same value goes to `Ui.menu_action` in the bar, to a context menu and to a toolbar button, and all three follow its `title` and `enabled` signals. The Human Interface Guidelines ask for every toolbar item and every context menu item to be in the menu bar too, and a shared value makes that the short way to write it. There is no registry and no command identifier: each use is its own element with its own listener, so the host learns nothing new and a mistyped identifier cannot exist. `key` belongs to the command, and only the menu bar acts on it, because AppKit resolves key equivalents through the main menu and context menus show none.

The `app` items go after About (Settings… belongs there), `file` items before Close Window, `edit` items after Select All, `view` items before Enter Full Screen, `window` items after Zoom, and `help` items under the search field. The standard items cannot be removed, so no app ships without Quit or Copy.

This differs from roc-native-windows in four ways. Windows items are a `MenuItem` tag union of props (`platform/Ui.roc:1001-1037`); here each builder returns an element, so `Engine.each` and `Engine.when` build and hide items. Windows' `shortcut : Str` is text drawn beside the item and registers no key (`platform/FluentOverlays.roc:1757-1764`); here `key` is a chord the system matches and draws. Windows items carry a `key : Str` identity for its host-managed menus; an engine element needs none. Windows has no system menu bar, and its `Dashboard.menu_bar` draws one inside the window (`platform/Dashboard.roc:1256-1277`); here the bar is the system's and its standard menus come from the host. `MenuAction`, `MenuToggle`, `MenuSubmenu` and `MenuSeparator` keep their meaning as `menu_action`, `menu_toggle`, a nested `menu` and `menu_separator`.

## Host work

Four new elements cross the wire, built with `Engine.element` like every other:

| Element | Attributes | Listener |
|---|---|---|
| `ui-menu-bar` | none | none |
| `ui-menu` | `title`, or `slot` (`app`, `file`, `edit`, `view`, `window`, `help`) | none |
| `ui-menu-item` | `title`, `enabled`, `icon`, `checked` (a toggle only), the keymap property | `select` (text, empty), or `change` (checked) for a toggle |
| `ui-menu-separator` | none | none |

None of them has a view. `makeView` returns early for them as it does for `ui-hover` (`host/Views.swift:193`), and `shownNode` answers `nil` so a stack skips them (`host/Hover.swift:93-96`). A menu element outside a menu, or any other element inside one, is a fatal error that names both.

`host/Menus.swift` mirrors the subtree. Each `ui-menu` node owns an `NSMenu` and each item node an `NSMenuItem`. The tree commands that insert, move, remove and clear nodes (`host/Host.swift:245-349`) mark the owning menu, and the host rebuilds a marked menu's items after the batch, as it refreshes a view's children (`host/Host.swift:42-43`). An attribute change sets the one `NSMenuItem` property. An item made by `Engine.each` is a template clone with no engine id, and its event routes through the nearest node that has one (`host/Host.swift:207-211`), as a list row's does.

`Engine.Chord` is opaque outside the engine, so `Ui.roc` cannot write a chord as an attribute. For an item with a `Key`, `Ui.menu_action` and `Ui.menu_toggle` attach `Engine.on_key` with a one-chord `Engine.Keymap.prevent` and a handler that does nothing. The engine renders that keymap as property row 4, which the host already keeps as the node's `keymap-down` attribute (`host/Host.swift:453-460`, and `host/Templates.swift` for a template's hole) and decodes with `Keymap` (`host/Keys.swift:9-58`). The host reads the first entry and never sends a key event to the item. It maps the chord to `keyEquivalent` and `keyEquivalentModifierMask`: a letter in lower case; Ctrl, Alt, Shift and Meta to Control, Option, Shift and Command; `Enter` to a carriage return; `Backspace` to U+0008 and `Delete` to U+007F, as Apple documents; the arrow and function keys to AppKit's function-key characters. A key name with no AppKit equivalent is a fatal error that names it. After "Take roc-signals engine 0.10.0 and own the platform's services" an entry has a fifth modifier, primary, which is Command here and maps to the Command mask as Meta does.

Every app item's target is one host object and its action one method. That method sends the item's `select` event through `dispatch` (`host/Host.swift:187-203`), or for a toggle the `change` event with the opposite of the `checked` attribute, and the checkmark keeps showing the engine's state until it answers, as a checkbox does (`host/Views.swift:1054-1060`). The target adopts `NSMenuItemValidation`: `validateMenuItem(_:)` answers the node's `enabled` attribute, and false while the window has a sheet attached, since the open and save panels are sheets (`host/Files.swift:387`, `host/Files.swift:428`). The standard items keep their empty target and AppKit's own validation.

AppKit calls the action on the main thread after menu tracking ends, and the choice is one engine turn. An engine turn can also run while a menu is open, when an effect's answer hops to the main queue, and it can remove or disable the item about to be chosen. So the action checks that the item's node is still mounted and enabled, and sends nothing when it is not. A local monitor is not called during menu tracking, so no key handler runs while a menu is open.

The most recently mounted `ui-menu-bar` is the one shown, the rule document key handlers follow (`host/Keys.swift:178-180`), and removing it restores the one before. With none mounted the bar is the standard one. Once an app has several windows the bar shown should be the main window's, a rule for the work that adds them. `retire` (`host/App.swift:111-121`) drops the mirror, so a reload builds the bar again from the fresh tree.

`(press "cmd+n")` in a spec now reaches the item: the ordered key function looks the chord up among the app's items, in bar order, and chooses the first enabled one.

`NSMenu`, `NSMenuItem` and `NSImage` are in the catalog already, and the function-key characters are numbers. No catalog change is expected.

## Modelling

Quint: `models/menu_mirror.qnt` models the mirror in `host/Menus.swift`, replay only: every transition is on the main thread. It depends on "Check host state machines with Quint models in the gate". The interleaving that matters is an engine turn while a menu is open: an effect's answer hops to the main queue, and that turn can remove or disable the item the person is about to choose. The effect runs elsewhere, and the turn it causes runs on the main thread like every other transition here.

- State: the engine's menu nodes (parent, kind, `enabled`, `checked`, mounted or not); the menus marked for a rebuild; the items each `NSMenu` shows; the mounted `ui-menu-bar` nodes in mount order and the one shown; whether a sheet is attached; the menu being tracked, if any; and the events sent.
- Actions, named as the host's: `insertItem`, `removeItem`, `setItemAttr` and `rebuildMarked` (a batch of tree commands and the refresh after it), `mountBar`, `forget`, `beginTracking`, `endTracking`, `validateMenuItem`, `itemChosen` (AppKit calls the item's action), `attachSheet`, `endSheet`, and `retire`.
- Invariants. `invMirrorMatchesTree`: after `rebuildMarked` every menu shows its mounted item nodes in tree order. `invNewestBarShown`: the bar shown holds the newest mounted bar's items, and the standard bar alone when none is mounted. `invStandardItemsStay`: every standard item is in the bar whatever the app declared. `invNoEventForGoneItem`: choosing an item whose node was removed while its menu was open sends nothing. `invNoEventWhileDisabled`: no event is sent for an item whose `enabled` is false when its action runs. `invNoChoiceUnderSheet`: no app item sends while a sheet is attached. `invCheckFollowsEngine`: at rest an item's checkmark equals its `checked` attribute. `invNothingAfterRetire`: after `retire` no item of the old tree sends.
- Witnesses: `itemRemovedWhileMenuOpenTest`; `itemDisabledWhileMenuOpenTest`; `secondBarMountsThenGoesTest`; `eachItemsReorderedTest`; `reloadWhileMenuOpenTest`; `choiceUnderSheetRefusedTest`.
- Host test: `host/tests/MenuMirrorModelTests.swift` replays the model's traces, restates each witness as a case of the same name, and runs a seeded walk. An `NSMenu` and its items are built and read with no window, and the test calls the action method where AppKit would.

This issue also extends `models/key_dispatch.qnt`: app items join its menu items through `insertItem`, `removeItem` and `setItemAttr`, `press` chooses among them, and it gains `invPressChoosesFirstEnabled`, that `press` runs the first enabled app item with the chord in bar order and no other.

roc-star: a new `menus` family over the staged platform, which depends on "Check pure Roc with roc-star correctness and performance suites". A suite mounts a view with the engine's pure driver, as Windows' `Ui` tests do (`roc-native-windows/platform/Ui.roc:3913-3917`), and reads the commands.

- `tests/star/menus/correctness.roc`, target `menu tree`. It generates a bar: any of the six slots filled, up to four menus of its own, items that are actions, toggles, separators and submenus three deep, titles from arbitrary text, and a key that is `NoKey` or a generated chord. Mounting answers commands and never crashes. The commands hold one `ui-menu-item` for each item, in the declared order. A slot's menu carries `slot` and no `title`. An item with `Key(chord)` carries one keymap property, which reads under the host's grammar (`host/Keys.swift:7-58`) as one preventing entry with that chord's modifiers and key; an item with `NoKey` carries none. The suite holds a reader of that grammar in Roc.
- `tests/star/menus/perf.roc`: mounting a bar of n items is `Linear` in n, over 64, 128, 256, 512, 1,024 and 2,048 items, for items written out and for items made by `Engine.each` over n rows.
- `examples/starter/tests/star/correctness.roc` gains a `playback commands` target over Music's `logic/` package: for a queue built by any sequence of add, remove, next and previous, the decision that enables Next is true exactly when `Queue.next` moves to another song (`examples/starter/logic/Queue.roc:94-107`), and the same for Previous.

## Tests

Two spec additions. `(menu "File" "New To-Do")` chooses an app item by its path of titles. It runs the item's action as a click would and shows no menu, so it needs no pointer and no focus. A disabled item fails the step as a disabled button does (`host/Spec.swift:187`), and a standard item fails it with a sentence that says the item is the system's. `expect-menu-bar` shows app items among the standard ones, with `:enabled #f` and `:checked #t` where they hold.

Music's specs choose each Playback item, expect Next disabled on the last song, toggle Show Lyrics from the menu and with `(press "cmd+l" :heard true)`, and expect the bar. To-Do has a spec that presses Command-N and one that chooses File > New To-Do.

The cases no real app has go in the fixture app `tests/apps/menus`, which "Give every app the standard App, File, Edit, View, Window and Help menus" creates and the gate runs: a submenu inside a submenu, items made by `Engine.each` that are reordered, two bars mounted at once, a menu element outside a menu (the fatal sentence), and a menu item and a `Ui.shortcut` on one chord, where the item's handler runs.

`platform/Ui.roc` has `expect`s for each builder's element and attributes.

## Documentation

- `docs/commands.adoc`: a new section, "Give an app commands and menus" (how-to). Its steps are to declare a `Ui.Command`, place it in a slot of the menu bar, enable it from a signal, add a toggle, and choose it in a spec. Each step quotes Music's `src/Commands.roc` or its spec, which the gate runs, and the section links to the reference for every builder it uses.
- `docs/ui.adoc` (reference): "Menus" gains the six slots and where a slot's items land, menus of the app's own and their place in the bar, toggles, submenus, and the limits: the standard items cannot be dropped, the newest mounted bar is the one shown, and a key name AppKit has no equivalent for stops the app with a sentence. "Builders" and "Props" gain the rows. "Keys" says `Ui.command` is now `Ui.command_key`. The table at the top of `platform/Ui.roc` gains the four elements.
- `docs/architecture-views.adoc` (explanation): "The vocabulary on the wire" gains the four elements and their attributes. "Keys" gains how a chord crosses as the keymap property. A new "Menus" section after "Keys" describes the mirror, validation, the action's check and what `retire` drops, with a Mermaid sequence diagram of a choice made after an engine turn removed the item.
- `docs/specs.adoc` (reference): "Steps" gains `menu`, and "Dumps" the `:enabled` and `:checked` forms.
- `models/README.md`: the inventory gains `menu_mirror`. `scripts/star.roc` registers the `menus` family.
- Release notes: "Declare menus with `Ui.menu_bar` and share a `Ui.Command` between them. `Ui.command` is renamed `Ui.command_key`."

## Examples

Music (`examples/starter`) is the main home, since a music player has commands a person expects in the menu bar. It gains a Playback menu with Play or Pause on Space, Next and Previous, and View > Show Lyrics as a toggle on Command-L in place of its `Ui.shortcut` (`examples/starter/src/Player.roc:248`). Next and Previous are greyed at the ends of the queue. Each is one `Ui.Command` in a new `src/Commands.roc`, whose comments say what a command is, why its `enabled` is a signal over the queue, and what to copy to add a command of your own. Its keys are listed in its row of the manual's examples table (`docs/examples.adoc`), and the walkthrough is the manual's "Give an app commands and menus"; its `README.md` gains nothing.

To-Do (`examples/todos`) moves New To-Do from its `Ui.shortcut` (`examples/todos/src/main.roc:138`) to File > New To-Do, with a comment that a key a person would look for in a menu belongs on a menu item.

The fixture app `tests/apps/menus` gains a screen that holds the cases under Tests that no real app has.

## Open questions

`Ui.command("n")` is already the chord of Command and a key (`platform/Ui.roc:740-741`), and this adds the type `Ui.Command`. The two read badly side by side. I recommend renaming the chord builder to `Ui.command_key` in this change; before 1.0 that is a line in the release notes.

Should the chord cross as the keymap property or as a plain attribute? I recommend the keymap property now. It needs no engine release, and the author's API is the same either way. If roc-signals later exposes a chord's parts, `Ui.roc` writes an attribute and the idle `on_key` goes.

Should an app be able to drop a standard menu or item? I recommend no for now. Every case I found (an app with no documents still closes its window, an app with no text still gets Copy disabled by validation) is handled by AppKit greying the item.

## References

- roc-native-windows: `platform/Ui.roc:1001-1065` (`MenuItem`, `menu_button`, `context_menu`), `docs/ui.adoc:300-304`, `platform/Dashboard.roc:1256-1277` (`menu_bar`).
- `NSMenu`: https://developer.apple.com/documentation/appkit/nsmenu
- `NSMenuItem`: https://developer.apple.com/documentation/appkit/nsmenuitem
- `NSMenuItem.keyEquivalent`, with the Backspace and Delete characters: https://developer.apple.com/documentation/appkit/nsmenuitem/keyequivalent
- `NSMenuItemValidation`: https://developer.apple.com/documentation/appkit/nsmenuitemvalidation
- Enabling menu items: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- The menu bar: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- Toolbars ("Make every toolbar item available as a command in the menu bar"): https://developer.apple.com/design/human-interface-guidelines/toolbars
- Context menus: https://developer.apple.com/design/human-interface-guidelines/context-menus
