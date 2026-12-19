---
title: Declare an app's commands and menus with Ui.menu_bar
area: menus
kind: feature
size: L
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Match a key against the focused element, the menu bar, then Ui.shortcut", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/Menus.swift, host/window/Views.swift, host/window/Hover.swift, host/app/Host.swift, host/app/App.swift, host/window/Keys.swift, host/app/Templates.swift, host/driver/Script.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/menu_mirror.qnt (new), models/key_dispatch.qnt, host/tests/MenuMirrorModelTests.swift (new), tests/star/menus/ (new), tests/apps/menus/, examples/starter/, examples/todos/, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, models/README.md, scripts/star.roc]
---

An app declares its commands once, each with a title, a handler, a key equivalent, an icon, and an enabled signal, and puts them in the system menu bar—inside standard menus or custom menus. Titles, checkmarks, and enabled states follow signals, and `Engine.each` populates dynamic menus such as Open Recent. Today an app cannot add menu items (`host/app/Menus.swift` builds standard items alone, and `docs/ui.adoc` says custom menus are unbuilt).

## Proposed API

```roc
## The key that runs a command from the menu bar: any chord `Ui.command_key`
## or `Ui.plain_key` builds, such as `Key(Ui.command_key("s"))`.
KeyEquivalent : [NoKey, Key(Engine.Chord)]

## A command: title, action, optional key equivalent, optional icon, and
## enabled signal. One value can be shared across the menu bar, a context
## menu, and a toolbar. `key` takes effect in the menu bar only.
Command(ctx) := {
	title : Signal(ctx, Str),
	on_run : Handler(ctx),
	key : KeyEquivalent ?? NoKey,
	icon : Icon ?? NoIcon,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

## Build a primary (Command) chord for `Ui.shortcut` and `Ui.Command`.
## Renamed from `Ui.command` to avoid colliding with `Ui.Command`.
command_key : Str -> Engine.Chord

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
## `on_toggle` receives the requested boolean state.
menu_toggle : Signal(ctx, Str), MenuToggleProps(ctx) -> Elem(ctx)

## A menu titled `title`: an app menu in the menu bar, or a submenu when
## nested inside another menu.
menu : Signal(ctx, Str), List(Elem(ctx)) -> Elem(ctx)

## A separator line between groups of items.
menu_separator : () -> Elem(ctx)

## Items an app adds to the standard menus. The host preserves standard
## items and places these in each slot.
MenuBarProps(ctx) := {
	app : List(Elem(ctx)) ?? [],
	file : List(Elem(ctx)) ?? [],
	edit : List(Elem(ctx)) ?? [],
	view : List(Elem(ctx)) ?? [],
	window : List(Elem(ctx)) ?? [],
	help : List(Elem(ctx)) ?? [],
}

## The app's menu bar: standard menus with the app's slotted items plus
## `menus` between View and Window. It has no view and can sit anywhere in
## the tree.
menu_bar : MenuBarProps(ctx), List(Elem(ctx)) -> Elem(ctx)
```

```roc
new_note : Ui.Command(_)
new_note = { title: "New Note", on_run: add_note, key: Key(Ui.command_key("n")) }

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

One `Ui.Command` record feeds `Ui.menu_action`, context menus, and toolbar buttons, keeping titles, icons, and enabled states consistent without command ID registries. `roc-native-windows` defines a `MenuItem` tag union with display-only shortcut strings (`roc-native-windows/platform/Ui.roc`) and in-window `Dashboard.menu_bar`; here each builder returns an `Elem(ctx)` so `Engine.each` and `Engine.when` work directly, and `key` registers real system shortcuts.

Slot placement: `app` items go after About (e.g., Settings…), `file` items before Close Window, `edit` items after Select All, `view` items before Enter Full Screen, `window` items after Zoom, and `help` items below the Help search field. Standard items cannot be removed.

## Host work

Four viewless elements cross the wire (`makeView` returns `nil`, `shownNode` returns `nil` in `host/window/Hover.swift`). Mounting a menu element outside a menu/menu-bar, or a view-bearing element inside one, is a `fatal` error naming both elements:

| Element | Attributes | Listener |
|---|---|---|
| `ui-menu-bar` | none | none |
| `ui-menu` | `title`, or `slot` (`app`, `file`, `edit`, `view`, `window`, `help`) | none |
| `ui-menu-item` | `title`, `enabled`, `icon`, `checked` (toggles only), `keymap-down` (property 4) | `select` (empty) or `change` (toggle) |
| `ui-menu-separator` | none | none |

`host/app/Menus.swift` mirrors the subtree on `@MainActor`:

- Tree sync: each `ui-menu` owns an `NSMenu` and each `ui-menu-item` an `NSMenuItem`. Tree mutations (`INST`, `MOVE`, `REMOVE`, `CLEAR` in `host/app/Host.swift`) mark the owning menu dirty; `Menus.rebuildMarked()` updates marked menus after the batch (`apply`). Attribute updates update the single `NSMenuItem` property (`title`, `isEnabled`, `state`, `image`, `keyEquivalent`). Template clones from `Engine.each` route events via `Host.route(_:)`.
- Key equivalent decoding: `Engine.Chord` is opaque, so `menu_action` and `menu_toggle` attach an idle `Engine.on_key` with a one-chord `Engine.Keymap.prevent`. `Keymap` (`host/window/Keys.swift`) decodes property 4 (`keymap-down`, including template holes in `host/app/Templates.swift` and the Protocol 25/26 primary flag `P`, mapped to Command alongside `M`), and never delivers key events directly to `ui-menu-item`s. Key name mapping to `NSMenuItem.keyEquivalent`: single ASCII letter lowercased (Shift carried in `keyEquivalentModifierMask`), `Enter` -> `\r`, `Tab` -> `\t`, `Backspace` -> `NSDeleteCharacter` (`\u{7f}`, `0x7F`, not `NSBackspaceCharacter` `0x08` because Mac keyboards emit `0x7F` for backward delete `⌫` and `NSDeleteCharacter` both displays `⌫` and matches `performKeyEquivalent`), forward `Delete` -> `NSDeleteFunctionKey` (`\u{f728}`, `0xF728`, matching `Fn+Delete` / `⌦`), `Escape` -> `\u{1b}`, arrows and `F1`..`F12` -> AppKit's `NS*FunctionKey` scalars. Because an unmodified `Backspace` or `Delete` `NSMenuItem.keyEquivalent` flashes the menu bar or conflicts with text editing on macOS, `Backspace` and `Delete` menu key equivalents require at least one non-Shift modifier (such as `⌘⌫` via `Ui.command_key("Backspace")`); an unmodified `Backspace`/`Delete` menu key equivalent or an unknown key name stops with `fatal` naming the key and recommending `Ui.command_key("Backspace")` or `Ui.edit_command(Delete, ...)`.
- Validation and nested tracking loop safety: all app `NSMenuItem`s share one `@MainActor` target object implementing `NSMenuItemValidation`. While an `NSMenu` is tracking (`menuWillOpen`..`menuDidClose`), AppKit runs a nested run loop where async effect answers in `TurnQueue` can still execute turns that disable or remove items or attach a sheet. Therefore `validateMenuItem(_:)` returns `false` if the node is unmounted, disabled (`enabled == "false"`), or any attached sheet/alert is active on the target window, and the action handler re-checks at click time that the node is still mounted, enabled, and not blocked by an attached sheet before calling `Host.send` (`invNoEventForGoneItem`, `invNoEventWhileDisabled`, `invNoChoiceUnderSheet`). For a toggle, it sends the inverse of `checked` while keeping the checkmark at the engine's current attribute until Roc updates it.
- Active menu bar and reload: the most recently mounted `ui-menu-bar` is active (removing it restores the previous one, or the standard bar when none remains; per-window activation joins when multiple windows exist). `Host.retire()` (`host/app/App.swift`) drops the mirror and restores the standard bar before reload.
- Spec `(press ...)`: `hearInMenu` (`host/window/Keys.swift`) searches active app-declared `NSMenuItem`s in bar order, skipping system standard items, and triggers the first enabled match.

No new symbols join `host/interfaces.json` (`NSMenu`, `NSMenuItem`, `NSImage` are already present).

## Modelling

Quint: `models/menu_mirror.qnt` (`module menu_mirror_rules` with `const` bounds and `module menu_mirror`, replay only on `@MainActor`) models the mirror in `host/app/Menus.swift`.

- State: engine menu nodes (parent, kind, `enabled`, `checked`, mounted), dirty menus marked for rebuild, mirrored `NSMenu` items, mounted `ui-menu-bar` stack and active bar, `hasSheet` flag, `trackingMenu` flag, and sent events.
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `insertItem`, `removeItem`, `setItemAttr`, `rebuildMarked`, `mountBar`, `forget`, `beginTracking`, `endTracking`, `validateMenuItem`, `itemChosen`, `attachSheet`, `endSheet`, `retire`.
- Invariants (`allInvariants`): `invMirrorMatchesTree`, `invNewestBarShown`, `invStandardItemsStay`, `invNoEventForGoneItem`, `invNoEventWhileDisabled`, `invNoChoiceUnderSheet`, `invCheckFollowsEngine`, `invNothingAfterRetire`.
- Witnesses: `itemRemovedWhileMenuOpenTest`, `itemDisabledWhileMenuOpenTest`, `secondBarMountsThenGoesTest`, `eachItemsReorderedTest`, `reloadWhileMenuOpenTest`, `choiceUnderSheetRefusedTest`.
- Host test: `host/tests/MenuMirrorModelTests.swift` replays generated traces against `Menus` without requiring a visible window, restates all six witnesses, runs a seeded walk, and unit-tests `NSMenuItem.keyEquivalent` mapping for `Backspace` (`0x7F` `NSDeleteCharacter`, distinct from `0x08` `NSBackspaceCharacter`) and forward `Delete` (`0xF728` `NSDeleteFunctionKey`), matching `⌘⌫` while rejecting unmodified `Backspace`/`Delete` menu items.

Also extends `models/key_dispatch.qnt` so app-declared menu items join via `insertItem`, `removeItem`, and `setItemAttr`, adding `invPressChoosesFirstEnabled`.

roc-star: adds the `menus` family (`scripts/star.roc`), mounting views via the engine's pure test driver:

- `tests/star/menus/correctness.roc` (`menu tree` target): generates bars with all 6 slots, up to 4 custom menus, actions/toggles/separators/submenus 3 deep, arbitrary UTF-8 titles, and `NoKey`/`Key(chord)`. Verifies command stream preserves item count and order, slots emit `slot` without `title`, `Key(chord)` emits a valid `keymap-down` entry decoded by a pure Roc `Keymap` grammar parser in `platform/UiWords.roc`, and `NoKey` emits none.
- `tests/star/menus/perf.roc`: mounting `n` items (both static and `Engine.each`) is `Linear` over 64, 128, 256, 512, 1,024, and 2,048 items.
- `examples/starter/tests/star/correctness.roc`: `playback commands` target verifying Next/Previous enabled state matches `Queue.next`/`Queue.previous` across generated queue edits.

## Tests

- `(menu "File" "New To-Do")` (`cli/Spec.roc`, `cli/SpecRun.roc`, `host/driver/Spec.swift`) runs an app item's action by path, failing cleanly on disabled items or system standard items.
- `expect-menu-bar` adds `:enabled #f` and `:checked #t` on app items.
- Music (`examples/starter`) specs exercise Playback items, disabled Next on the last song, Show Lyrics toggle via menu and `(press "cmd+l" :heard true)`, and `expect-menu-bar`. To-Do (`examples/todos`) tests Command-N and `(menu "File" "New To-Do")`.
- `tests/apps/menus` covers nested submenus, reordered `Engine.each` items, stacked `ui-menu-bar`s, `⌘⌫` (`Backspace` -> `0x7F`) and `⌘⌦` (forward `Delete` -> `0xF728`) menu items, fatal error for unmodified `Backspace`/`Delete` menu equivalents or misplaced menu elements, and an app menu item shadowing a `Ui.shortcut` on the same chord.
- `platform/Ui.roc` and `platform/UiWords.roc` add `##`-documented `expect`s for builders, `Keymap` property round-trips, and negative key-name validation.

## Documentation

- `docs/commands.adoc`: new section "Give an app commands and menus" (how-to) quoting Music's `src/Commands.roc` and specs.
- `docs/ui.adoc` (reference): "Menus" adds the six slots, custom menus, toggles, submenus, non-removable standard items, newest-bar rule, `Backspace`/`Delete` menu key equivalent modifier requirement (e.g. `⌘⌫` to avoid menu-bar flashing during text editing, using `Ui.edit_command(Delete, ...)` for unmodified Delete), and unknown key name failure; "Builders"/"Props" add rows; "Keys" documents `Ui.command_key` rename; `platform/Ui.roc` top table adds the 4 elements; `docs/search-config.tsv` adds `menu_bar`, `menu`, `menu_action`, `menu_toggle`, `menu_separator`, `command_key`, `Command`.
- `docs/architecture-views.adoc`: "The vocabulary on the wire", "Keys" (keymap property and macOS `NSBackspaceCharacter` `0x08` vs `NSDeleteCharacter` `0x7F` vs `NSDeleteFunctionKey` `0xF728` `NSMenuItem.keyEquivalent` quirks), and new "Menus" section with Mermaid sequence diagram of an item removed while a menu is open.
- `docs/specs.adoc`: `menu` step, `:enabled`, and `:checked`.
- `docs/conventions.adoc` and `models/README.md`: register `menu_mirror` and `menus` family.
- Release notes: "Declare menus with `Ui.menu_bar` and share a `Ui.Command` between them. Breaking: `Ui.command` is renamed `Ui.command_key`."

## Examples

Music (`examples/starter`) moves playback actions and `Command-L` Show Lyrics from `Ui.shortcut` (`examples/starter/src/Player.roc`) into `src/Commands.roc` and a Playback/View menu, with `cli/Bundle.roc` regenerated. To-Do (`examples/todos`) moves `Command-N` from `Ui.shortcut` (`examples/todos/src/main.roc`) into File > New To-Do. Both link from `docs/examples.adoc`.

## Decisions

`Ui.command` is renamed to `Ui.command_key` so `Ui.Command` keeps the clean type name before 1.0, updating all callers (`examples/starter`, `examples/todos`, `tests/apps/builders`) and noting the break in release notes. `KeyEquivalent` passes across the wire via `Engine.on_key` / `keymap-down` so no engine release is needed to unpack opaque `Engine.Chord`. Standard menus and items stay non-removable because AppKit validation disables inapplicable items automatically, guaranteeing Quit, Close Window, and Copy remain present. On macOS, `Backspace` maps to `NSDeleteCharacter` (`0x7F`) rather than `NSBackspaceCharacter` (`0x08`), forward `Delete` maps to `NSDeleteFunctionKey` (`0xF728`), and both require a modifier such as `⌘⌫` in `NSMenuItem.keyEquivalent` so deleting text in a field never flashes the menu bar or fires a menu item unexpectedly.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` expose `KeyEquivalent`, `Command`, `MenuToggleProps`, `MenuBarProps`, `menu_action`, `menu_toggle`, `menu`, `menu_separator`, `menu_bar`, rename `command` -> `command_key`, and include `##`-documented `expect`s.
- [ ] `host/app/Menus.swift` mirrors `ui-menu-bar`/`ui-menu`/`ui-menu-item`/`ui-menu-separator` on `@MainActor`, maps keys including `P` primary chords, `Backspace` -> `NSDeleteCharacter` (`0x7F`, not `NSBackspaceCharacter` `0x08`), and forward `Delete` -> `NSDeleteFunctionKey` (`0xF728`), requires a non-Shift modifier (such as `⌘⌫`) on `Backspace`/`Delete` menu equivalents, enforces `NSMenuItemValidation` and action-time mounted/enabled/no-sheet checks across nested tracking loops, restores previous bars on unmount/`retire()`, and stops with `fatal` on invalid nesting, unmodified `Backspace`/`Delete` menu items, or unknown keys.
- [ ] `models/menu_mirror.qnt` and `models/key_dispatch.qnt` pass `quint test` and `quint run --mbt`; `host/tests/MenuMirrorModelTests.swift` passes trace replay, witnesses, `Backspace`/`Delete` `NSMenuItem.keyEquivalent` quirk tests, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/menus/{correctness,perf}.roc` (`Linear` up to 2,048 items) and `examples/starter/tests/star/correctness.roc` pass; `(menu ...)` step, `:enabled`/`:checked` dumps, Music/To-Do/`tests/apps/menus` specs pass.
- [ ] `docs/ui.adoc`, `docs/commands.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/conventions.adoc`, `docs/search-config.tsv`, `models/README.md`, `scripts/star.roc`, and `cli/Bundle.roc` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `platform/Ui.roc` (`MenuItem`, `menu_button`, `context_menu`), `docs/ui.adoc`, `platform/Dashboard.roc` (`menu_bar`).
- `NSMenu`: https://developer.apple.com/documentation/appkit/nsmenu
- `NSMenuItem` & `keyEquivalent`: https://developer.apple.com/documentation/appkit/nsmenuitem/keyequivalent
- `NSMenuItemValidation`: https://developer.apple.com/documentation/appkit/nsmenuitemvalidation
- Enabling menu items: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- Human Interface Guidelines: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar, https://developer.apple.com/design/human-interface-guidelines/toolbars, https://developer.apple.com/design/human-interface-guidelines/context-menus
