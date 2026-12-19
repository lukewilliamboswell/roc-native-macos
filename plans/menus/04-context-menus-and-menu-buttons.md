---
title: Add context menus and pull-down menu buttons
area: menus
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Menus.swift, host/Views.swift, host/Hover.swift, host/Lists.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/menu_mirror.qnt, host/tests/MenuMirrorModelTests.swift, tests/star/menus/, tests/apps/menus, examples/starter, examples/contacts, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc]
---

An app gives any element a context menu, opened by a secondary click or Control-click, and adds buttons that pull down a menu of commands. Both take the menu items the menu bar takes, so one `Ui.Command` serves all three. Today no element has a menu of the app's: `platform/Ui.roc` has no menu builder, and the one menu-like control, `Ui.dropdown`, chooses a value from a list of titles (`platform/Ui.roc:579-591`).

## Proposed API

```roc
## `content`, with `items` as its context menu: a secondary click or
## Control-click anywhere in it opens the menu. Around a `Ui.row` it is the
## row's menu. An item's `key` is not shown and not matched here.
context_menu : List(Elem(ctx)), Elem(ctx) -> Elem(ctx)

## A menu button's items and look.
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

`Ui.context_menu` keeps the name and argument order of roc-native-windows (`platform/Ui.roc:1059-1065`). `Ui.menu_button` keeps its name and moves `items` into the props, where Windows passes three arguments (`platform/Ui.roc:1046-1057`): the style guide gives a record to a function of three arguments, and `ChoiceProps.choices` already sets that pattern here. The button's look props are `Ui.button`'s (`platform/Ui.roc:422-434`) in place of Windows' `emphasis` and `tooltip`.

## Host work

`ui-context-menu` has no view and two children: the content, whose view stands in its place as a `ui-hover`'s child does (`host/Hover.swift:93-96`), and a `ui-menu` that holds the items. The host mirrors that `ui-menu` into an `NSMenu` with the code the menu bar uses and assigns it to the content view's `menu` property. AppKit opens a view's menu on a secondary click or Control-click, and a click on a descendant with no menu of its own passes up to it. A text field being edited keeps AppKit's own text menu, which belongs to its field editor.

A context menu around a `ui-row` belongs to the row, and the list counts the wrapper as that row (`host/Lists.swift`). The list's table gets one host-owned menu whose delegate fills it in `menuNeedsUpdate(_:)` from the node of `NSTableView.clickedRow`, so the table draws its own ring around the clicked row and a click in the row's padding opens the menu too. A row that has not been shown yet has no views (`host/Host.swift:250-267`); the delegate only ever asks for a row under the pointer, which has.

`ui-menu-button` is an `NSPopUpButton` with `pullsDown` set, whose class is in the catalog (`host/interfaces.json:1980`). A pull-down shows its first item as its title, so the host keeps a hidden first item that holds the button's title and icon, and the mirrored items follow it. Its `enabled`, `bezel`, `icon`, `title-display`, `size` and frame attributes apply as a button's do.

The items are the same `ui-menu-item`, `ui-menu` and `ui-menu-separator` nodes, with the same target, action and validation as in the menu bar. The mirror leaves `keyEquivalent` empty in both menus: the Human Interface Guidelines keep key equivalents out of context menus, and AppKit matches them through the main menu.

AppKit runs a menu in a nested tracking loop on the main thread. The choice arrives after the menu closes and is one engine turn.

No new catalog symbol is expected.

## Modelling

Quint: this issue extends `models/menu_mirror.qnt` from "Declare an app's commands and menus with Ui.menu_bar", which stays replay only: every transition is on the main thread. A context menu and a menu button are the same mirror with another owner. The new interleaving is a list row that goes while its menu is open.

- State added: each menu's owner (the bar, a view, a list, a menu button), and for a list the row its menu was last filled from.
- Actions added: `menuNeedsUpdate` (the list's menu fills from the clicked row), `rowRemoved`, and `rowRecycled` (the list gives a row's views to another row).
- Invariants added. `invListMenuIsClickedRows`: the list's menu shows the items of the row under the click and never another row's. `invNoEventForGoneRow`: choosing an item after its row was removed sends nothing. `invNoKeyOutsideBar`: an item mirrored into a context menu or a menu button has no key equivalent, so one chord never has two items.
- Witnesses added: `rowRemovedWhileItsMenuIsOpenTest`; `rowRecycledBetweenTwoClicksTest`.
- Host test: `host/tests/MenuMirrorModelTests.swift` gains the three actions in its replay and its walk, and the two witnesses as cases of the same names. It calls `menuNeedsUpdate(_:)` with a row index where the table would.

roc-star: this issue extends the `menus` family.

- `tests/star/menus/correctness.roc` gains a `menu owners` target. It generates content, a menu and a menu button from the same item generator as `menu tree`. A `ui-context-menu` always has two children, the content first and one `ui-menu` second. A `ui-menu-button` has one `ui-menu` child that holds the items in order. One `Ui.Command` placed in the bar, in a context menu and in a menu button renders the same title, icon and `enabled` value in all three.
- `tests/star/menus/perf.roc` gains a workload: mounting a list of n rows, each inside a context menu of four items, is `Linear` in n, over 64, 128, 256, 512, 1,024 and 2,048 rows.

## Tests

Two steps. `(context-menu LOC "Rename")` chooses an item of the context menu around what LOC finds, by its path of titles, and fails with a sentence when LOC is inside no context menu. `(menu-button LOC "By Date")` does the same for the menu button LOC finds. A disabled item fails either step. A spec runs the item's action and shows no menu, so it needs no pointer.

A dump shows the wrapper and its item titles around its child, as `ui-hover` shows itself (`host/Dump.swift:51-53`): `(context-menu :items ("Play" "Remove from Queue") (row …))`. A menu button dumps as `(menu-button "Add Layer" :items ("Bars" "Wave"))`, with `:enabled #f` when disabled.

Music and Contacts each gain a spec that chooses from a row's context menu, and Music one that adds a layer from its menu button. `tests/apps/menus` holds the contrived cases: a context menu inside a context menu, one around a text field, and a menu button with no items.

## Documentation

- `docs/commands.adoc`, "Give an app commands and menus" (how-to) gains two steps: put a command in a row's context menu, and gather commands under a menu button. Both quote Music's queue row and its Add Layer button.
- `docs/ui.adoc` (reference): "Menus" gains context menus and menu buttons: what opens a context menu, that a row's menu covers the whole row, that a text field being edited keeps the system's text menu, that neither shows key equivalents, and that every item of a context menu should also be reachable elsewhere. "Builders" and "Props" gain the rows.
- `docs/architecture-views.adoc` (explanation): "The vocabulary on the wire" gains the two elements. "Menus" gains the owners and the list's one menu. "Lists" says a wrapped row counts as the row.
- `docs/specs.adoc` (reference): "Steps" gains the two steps and "Dumps" the two forms.
- Release notes: "Add `Ui.context_menu` and `Ui.menu_button`."

## Examples

Music (`examples/starter`) gains both where it has stand-ins today. A queue row gets a context menu with Play and Remove from Queue, the two commands its hidden-title buttons already run (`examples/starter/src/Panels.roc:87-88`). The preset editor's Add Layer is a dropdown whose first choice is its own title (`examples/starter/src/Editor.roc:56`), and it becomes a `Ui.menu_button`. The comments on the row say that one `Ui.Command` feeds its button and its menu, and that a context menu is a second way to a command and never the only one.

Contacts (`examples/contacts`) gains a context menu on its rows with Delete Contact. Its rows are `Ui.table_list` rows, so this is the example of the list's path, and its comment says why a row's menu is declared on the row. This lands with this issue, as "Polish contacts into an address book" plans for leaf changes.

Neither `README.md` gains a walkthrough. The contrived cases are in `tests/apps/menus`.

## References

- roc-native-windows: `platform/Ui.roc:1039-1065`, `docs/ui.adoc:300-304`.
- `NSResponder.menu`: https://developer.apple.com/documentation/appkit/nsresponder/menu
- `NSView.menu(for:)`: https://developer.apple.com/documentation/appkit/nsview/menu(for:)
- `NSTableView.clickedRow`, which names its use for contextual menus: https://developer.apple.com/documentation/appkit/nstableview/clickedrow
- `NSMenuDelegate`: https://developer.apple.com/documentation/appkit/nsmenudelegate
- `NSPopUpButton.pullsDown`: https://developer.apple.com/documentation/appkit/nspopupbutton/pullsdown
- Context menus: https://developer.apple.com/design/human-interface-guidelines/context-menus
