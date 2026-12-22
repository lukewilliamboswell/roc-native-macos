---
title: Add context menus and pull-down menu buttons
area: menus
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/app/Menus.swift, host/elements/ContextMenuKind.swift (new), host/elements/MenuButtonKind.swift (new), host/elements/Lists.swift, host/window/Hover.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/menu_mirror.qnt, host/tests/MenuMirrorModelTests.swift, tests/star/menus/, tests/apps/menus/, examples/starter/, examples/contacts/, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv]
---

An app gives any element a context menu, opened by secondary click or Control-click, and adds pull-down menu buttons. Both take the same menu items (`Ui.menu_action`, `Ui.menu_toggle`, `Ui.menu`, `Ui.menu_separator`) as `Ui.menu_bar`, so one `Ui.Command` works across all three. Today no element has an app-defined context menu or pull-down button (`Ui.dropdown` only chooses among titles).

## Proposed API

```roc
## `content`, with `items` as its context menu: secondary click or
## Control-click anywhere in it opens the menu. Around a `Ui.row` it is the
## row's menu. An item's `key` is omitted and not matched here.
context_menu : List(Elem(ctx)), Elem(ctx) -> Elem(ctx)

## A pull-down menu button's items and appearance.
MenuButtonProps(ctx) := {
	items : List(Elem(ctx)),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	bezel : Bezel ?? Push,
	icon : Icon ?? NoIcon,
	title_display : TitleDisplay ?? Visible,
	size : ControlSize ?? Regular,
	width : Length ?? Auto,
	squeeze : Squeeze ?? Standard,
}

## A button titled `title` that pulls down a menu of `items`.
menu_button : Signal(ctx, Str), MenuButtonProps(ctx) -> Elem(ctx)
```

```roc
Ui.context_menu(
	[Ui.menu_action(rename), Ui.menu_separator(), Ui.menu_action(delete_contact)],
	Ui.row({ on_select: open_contact }, [Ui.text(contact.name, {})]),
)

Ui.menu_button(
	"Sort",
	{
		icon: Symbol("arrow.up.arrow.down"),
		items: [
			Ui.menu_toggle("By Name", { checked: by_name, on_toggle: sort_by_name }),
			Ui.menu_toggle("By Date", { checked: by_date, on_toggle: sort_by_date }),
		],
	},
)
```

`Ui.context_menu` keeps the name and argument order of `roc-native-windows`. `Ui.menu_button` moves `items` into `MenuButtonProps` (keeping under 3 positional arguments per the style guide) and reuses `ButtonProps` appearance fields (`bezel`, `icon`, `title_display`, `size`, `width`, `squeeze`).

## Host work

Both controls register as `ElementKind`s under `host/elements/` (`ContextMenuKind.swift` and `MenuButtonKind.swift`):

- `ui-context-menu`: `make(_:)` returns `nil` (`shownNode` in `host/window/Hover.swift` unwraps child 0). It requires exactly two children, the content element first and one `ui-menu` second (any other structure stops with `fatal`). Mounting it makes no `NSMenu`. A window has one for all of them: its content view overrides `NSView.menu(for:)`, finds the deepest view under the event, walks up to the first node that a `ui-context-menu` wraps, and fills the window's menu with that node's items. So the innermost of nested menus opens, and a menu that nobody opens costs only its nodes. A popover's and a sheet's content view do the same. An editable text field's field editor keeps AppKit's text menu.
- List row context menus (`host/elements/Lists.swift`): `RowModel` treats a `ui-context-menu` wrapping a `ui-row` as the row's wrapper. `NSTableView` owns one host `NSMenu` whose `NSMenuDelegate.menuNeedsUpdate(_:)` checks `table.clickedRow`: if `0 <= clickedRow < rowCount`, it resolves that row's materialized node and mirrors its `ui-menu` items; if `clickedRow == -1` (click in empty space below rows), it clears `menu.removeAllItems()` so no row menu opens. A Control-click that opens the menu leaves the selection alone: `ListTable.mouseDown` passes it on without `ListBox.whileTracking`, which takes the highlights away before AppKit follows a press.
- `ui-menu-button`: builds an `NSPopUpButton` with `pullsDown = true` (`NSPopUpButton` is already in `host/interfaces.json`), keeps a hidden first item (index 0) holding the button's `title` and `icon`, and has no other item until it opens. `menuNeedsUpdate(_:)` of its menu's delegate then adds the `ui-menu` items after the first. Shared control attributes (`enabled`, `bezel`, `icon`, `title-display`, `size`, `width`, `height`, `squeeze`) apply identically to `Ui.button`. Empty `items` (`[]`) is valid and leaves the menu empty. A change to an item while its menu is closed changes the node and no `NSMenuItem`. While it is open, it updates that one item.
- Action and tracking safety: both reuse the `@MainActor` menu mirror (`host/app/Menus.swift`) with `keyEquivalent` forced to `""` (`invNoKeyOutsideBar`). While `NSMenu` runs its main-thread nested tracking loop, async effect answers in `TurnQueue` can remove, disable, or recycle a list row (`rowRecycled`). Every item action verifies the node is still mounted, belongs to the same row/owner, is enabled, and no sheet is attached before calling `Host.send` (`invNoEventForGoneRow`).

No new symbols join `host/interfaces.json`.

## Modelling

Quint: extends `models/menu_mirror.qnt` (`module menu_mirror_rules` + `module menu_mirror`, replay only on `@MainActor`).

- State added: each menu's owner (`Bar`, `View`, `List`, `MenuButton`), and for `List` the row index/node last populated into the shared menu.
- Actions added (`step = any { nondet ... }` for `--mbt`): `menuNeedsUpdate` (table fills menu from `clickedRow`), `rowRemoved`, `rowRecycled`.
- Invariants added (`allInvariants`): `invListMenuIsClickedRows`, `invNoEventForGoneRow`, `invNoKeyOutsideBar`, `invClosedMenuIsUnbuilt` (only the bar and the menu that is open have native items).
- Witnesses added: `rowRemovedWhileItsMenuIsOpenTest`, `rowRecycledBetweenTwoClicksTest`.
- Host test: `host/tests/MenuMirrorModelTests.swift` adds the three actions to trace replay and seeded walks plus both witness cases.

roc-star: extends `tests/star/menus/`:

- `correctness.roc` (`menu owners` target): generates content, context menus, and menu buttons from the item generator. Verifies `ui-context-menu` always emits `[content, ui-menu]`, `ui-menu-button` emits one `ui-menu` child in order, and one `Ui.Command` emits identical `title`, `icon`, and `enabled` attributes across bar, context menu, and menu button.
- `perf.roc`: mounting `n` rows each wrapped in a 4-item `context_menu` is `Linear` over 64, 128, 256, 512, 1,024, and 2,048 rows.

## Tests

- `(context-menu LOC "Rename")` and `(menu-button LOC "By Date")` steps (`cli/Spec.roc`, `cli/SpecRun.roc`, copied to `scripts/src/`, `host/driver/Spec.swift`) run the item's action by title path without opening a real menu, failing cleanly if disabled or missing.
- `Host.dumpWindow()` (`host/driver/Dump.swift`) reads the nodes, so it opens no menu, and prints `(context-menu :items ("Play" "Remove from Queue") (row …))` and `(menu-button "Add Layer" :items ("Bars" "Wave"))` (with `:enabled #f` when disabled).
- Music (`examples/starter`) specs trigger a queue row's context menu and add a layer via the Add Layer menu button. Contacts (`examples/contacts`) spec triggers Delete Contact on a row's context menu.
- `tests/apps/menus`: nested context menus, context menu around a text field, right-click outside table rows (`clickedRow == -1`), empty `menu_button`, and invalid `ui-context-menu` child structure (`fatal`).
- `platform/Ui.roc`: `##`-documented `expect`s for `context_menu` and `menu_button`.

## Documentation

- `docs/commands.adoc`, "Give an app commands and menus" (how-to): adds context menu and menu button steps quoting Music.
- `docs/ui.adoc` (reference): "Menus" documents context menus, full-row click coverage, text-field editor preservation, omitted key equivalents, and HIG parity; "Builders"/"Props" add rows; `docs/search-config.tsv` adds `context_menu`, `menu_button`, and `MenuButtonProps`.
- `docs/architecture-views.adoc`: "The vocabulary on the wire", "Menus", and "Lists" (wrapped row counting).
- `docs/specs.adoc`: `(context-menu ...)`, `(menu-button ...)`, and dump forms.
- Release notes: "Add `Ui.context_menu` and `Ui.menu_button`."

## Examples

Music (`examples/starter/src/Panels.roc` and `Editor.roc`) wraps queue rows in `Ui.context_menu` (`Play`, `Remove from Queue`) sharing `Ui.Command`s with the row buttons (`cli/Bundle.roc` regenerated), and replaces the Add Layer dropdown workaround with `Ui.menu_button`. Contacts (`examples/contacts/src/main.roc`) adds a Delete Contact context menu on its `table_list` rows.

## Performance

- **What can grow:** Elements with a context menu, rows of a list, items in a menu and menu buttons. Opening a row's menu must not depend on the number of rows, and a closed menu should cost little at mount.
- **Record:** Music's and Contacts' menu specs, and a scenario in `bench/app` with rows that each have a menu at 64, 1,024 and 16,000 rows, and menus of 4, 32 and 256 items.
- **Expected cost:** Rows in sight are the only rows with menu nodes, and a list has one native menu, filled when opened. Opening makes no turn, and choosing is 1 turn. A command's change updates the items that show it. Mount grows linearly in the menus mounted and not with the list's length, and has `menu-item-build = 0`. Opening builds the items of the menu that opens.
- **Look for:** The shared row menu filled on each scroll or update, the same command signal read again for each row, and a whole popup rebuilt for one title.
- **Queries:** `turns`, `syncs` (`view-create`, `attr-apply`, `row-materialize`) and `allocations`. `menu-item-build` joins `sync_work` with this change, and `idle_work` for a menu that opens between updates.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `context_menu`, `MenuButtonProps`, and `menu_button` with `##`-documented `expect`s.
- [ ] `host/elements/ContextMenuKind.swift`, `host/elements/MenuButtonKind.swift`, `host/elements/Lists.swift`, and `host/app/Menus.swift` implement viewless `ui-context-menu` (including `NSTableView.clickedRow` delegate handling empty clicks cleanly), pull-down `NSPopUpButton` `ui-menu-button`, empty `keyEquivalent`s, and stale/recycled row action guards.
- [ ] `models/menu_mirror.qnt` passes `quint test` and `quint run --mbt` (all owner/row invariants and witnesses); `host/tests/MenuMirrorModelTests.swift` passes under plain, ASan, and TSan builds.
- [ ] `tests/star/menus/{correctness,perf}.roc` (`Linear` up to 2,048 rows), `(context-menu ...)`, `(menu-button ...)`, Music, Contacts, and `tests/apps/menus` specs pass.
- [ ] The scenario of `bench/app` passes at its three sizes: mounting builds no native item (`menu-item-build = 0`), and opening a row's menu is `constant` in the rows.
- [ ] `docs/ui.adoc`, `docs/commands.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, and `cli/Bundle.roc` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Ui.roc` (`menu_button`, `context_menu`), `docs/ui.adoc`.
- `NSResponder.menu`, `NSView.menu(for:)`: https://developer.apple.com/documentation/appkit/nsview/menu(for:)
- `NSTableView.clickedRow`: https://developer.apple.com/documentation/appkit/nstableview/clickedrow
- `NSMenuDelegate`: https://developer.apple.com/documentation/appkit/nsmenudelegate
- `NSPopUpButton.pullsDown`: https://developer.apple.com/documentation/appkit/nspopupbutton/pullsdown
- Human Interface Guidelines, Context menus: https://developer.apple.com/design/human-interface-guidelines/context-menus
