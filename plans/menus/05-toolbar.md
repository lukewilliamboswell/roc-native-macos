---
title: Add a window toolbar with Ui.toolbar
area: menus
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Toolbar.swift, host/Menus.swift, host/Views.swift, host/Hover.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/toolbar_items.qnt (new), host/tests/ToolbarItemsModelTests.swift (new), tests/star/menus/, tests/apps/menus, docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/README.md]
---

An app puts its most used commands in the window's toolbar, beside the title in the unified title bar. A toolbar button takes the `Ui.Command` a menu item takes, so its title, icon and enabled state are declared once. Today the window has no toolbar: the host makes it with a plain title bar (`host/App.swift:24-29`), and `Bezel` has a `Toolbar` button style that draws inside the content only (`platform/Ui.roc:149`).

## Proposed API

```roc
## Where the toolbar sits against the title (NSWindow.ToolbarStyle):
## `Unified` beside it, `UnifiedCompact` beside it with smaller margins,
## `Expanded` below it. `Automatic` leaves it to the system.
ToolbarStyle : [Automatic, Unified, UnifiedCompact, Expanded]

## What each item shows (NSToolbar.DisplayMode). `Standard` is the
## system's choice.
ToolbarDisplay : [Standard, IconOnly, IconAndLabel, LabelOnly]

## How a toolbar looks.
ToolbarProps := {
	style : ToolbarStyle ?? Automatic,
	display : ToolbarDisplay ?? Standard,
}

## The window's toolbar, holding `items` from leading to trailing. It has
## no view in the content and can sit anywhere in the window's tree.
toolbar : ToolbarProps, List(Elem(ctx)) -> Elem(ctx)

## A toolbar item's identity: unique in its toolbar, and the same at every
## launch.
ToolbarButtonProps := { key : Str }

## A toolbar button that runs `command`, showing its icon and title.
toolbar_button : Command(ctx), ToolbarButtonProps -> Elem(ctx)

## A toolbar menu's identity, items and look.
ToolbarMenuProps(ctx) := {
	key : Str,
	items : List(Elem(ctx)),
	icon : Icon ?? NoIcon,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

## A toolbar item titled `title` that pulls down a menu of `items`.
toolbar_menu : Signal(ctx, Str), ToolbarMenuProps(ctx) -> Elem(ctx)

## A fixed gap between two toolbar items.
toolbar_space : () -> Elem(ctx)

## A gap that takes the room left over, so the items after it sit at the
## trailing edge.
toolbar_flexible_space : () -> Elem(ctx)
```

```roc
new_contact : Ui.Command(_)
new_contact = { title: "New Contact", on_run: add_contact, key: Key(Ui.command("n")), icon: Symbol("plus") }

Ui.vstack({}, [
	Ui.menu_bar({ file: [Ui.menu_action(new_contact)] }, []),
	Ui.toolbar({ style: Unified }, [
		Ui.toolbar_button(new_contact, { key: "new" }),
		Ui.toolbar_flexible_space(),
		Ui.toolbar_menu("Add to Group", { key: "group", icon: Symbol("folder.badge.plus"), items: group_items }),
	]),
	people,
])
```

roc-native-windows' `Ui.toolbar` is a control inside the content (`platform/Ui.roc:1067-1108`, `docs/ui.adoc:467-487`). Here it is the window's `NSToolbar`, which the system draws in the title bar and collapses into an overflow menu when the window narrows. The names `toolbar` and `toolbar_button` and the `key` prop carry over. Four things change. A button takes a `Command` in place of a title with `on_press`, `enabled` and `icon` props, so it shares the menu item's declaration. `ToolbarProps.label` goes, because `NSToolbar` has no name to set. `toolbar_separator` becomes the two spaces, since AppKit's separator item is deprecated. `toolbar_menu` is new: `NSMenuToolbarItem` is the native way to put a menu in a toolbar.

## Host work

The elements, all without a view (`makeView` and `shownNode` skip them as they skip `ui-hover`, `host/Views.swift:193`, `host/Hover.swift:93-96`):

| Element | Attributes | Listener | AppKit |
|---|---|---|---|
| `ui-toolbar` | `style`, `display` | none | `NSToolbar`, `NSWindow.toolbarStyle` |
| `ui-toolbar-item` | `key`, `title`, `icon`, `enabled` | `select` | `NSToolbarItem` |
| `ui-toolbar-menu` | `key`, `title`, `icon`, `enabled`; one `ui-menu` child | none | `NSMenuToolbarItem` |
| `ui-toolbar-space`, `ui-toolbar-flexible-space` | none | none | the `space` and `flexibleSpace` identifiers |

A new `host/Toolbar.swift` holds an `NSToolbarDelegate`. The window whose tree holds the `ui-toolbar` gets `window.toolbar` set when the node mounts and cleared when it is removed. Each item's `key` is its `NSToolbarItem.Identifier`. The delegate answers the children's keys, in order, as both the default and the allowed identifiers, and builds each item in `toolbar(_:itemForItemIdentifier:willBeInsertedIntoToolbar:)`. An empty key, or one used twice in a toolbar, is a fatal error that names it. When the engine inserts, moves or removes a child, the host calls `insertItem(withItemIdentifier:at:)` and `removeItem(at:)` to match.

A button item shows the command's title as its label and its SF Symbol as its image, with `autovalidates` off and `isEnabled` set from the `enabled` attribute. Its action sends the node's `select` event through `dispatch` (`host/Host.swift:187-203`), one engine turn on the main thread. A menu item's menu is the mirror of its `ui-menu` child, built by the menu bar's code, with key equivalents left out. AppKit moves items that no longer fit into its overflow menu, where each keeps its label and action.

The toolbar adds height to the window's frame and none to its content. The host measures the room a window has with `window.contentRect(forFrameRect:)` (`host/Views.swift:860-865`), which Apple documents as taking the toolbar into account, so fitting the window to its content keeps working.

While a toolbar is mounted the View menu gains Show Toolbar with Option-Command-T (`toggleToolbarShown:`), a standard item with no target.

User customisation is off (`allowsUserCustomization` false): the engine's children are the toolbar.

The catalog gains five AppKit symbols, in a library it already has, each with its Apple documentation page as evidence: `_OBJC_CLASS_$_NSToolbar`, `_OBJC_CLASS_$_NSToolbarItem`, `_OBJC_CLASS_$_NSMenuToolbarItem`, `_NSToolbarSpaceItemIdentifier` and `_NSToolbarFlexibleSpaceItemIdentifier`. The build's audit names any other the Swift compiler references.

`NSWindow.toolbarStyle` needs macOS 11 and the platform's floor is macOS 15 (`docs/apps.adoc:259`).

## Modelling

Quint: `models/toolbar_items.qnt` models the toolbar's delegate in `host/Toolbar.swift`, replay only: every transition is on the main thread. It depends on "Check host state machines with Quint models in the gate". The host keeps two lists in step, the engine's children and the items `NSToolbar` holds, while the person can hide the toolbar and the app can reload.

- State: the engine's children as keys in order; the identifiers the toolbar holds in order; whether a toolbar is mounted; whether the person has hidden it; and the events sent.
- Actions, named as the host's: `mountToolbar`, `insertChild`, `moveChild`, `removeChild`, `removeToolbar`, `toggleToolbarShown` (View > Show Toolbar), `itemPressed`, and `retire`.
- Invariants. `invItemsMatchChildren`: after each batch the toolbar's identifiers are the children's keys in order. `invKeysUnique`: no identifier appears twice. `invHidingKeepsItems`: hiding and showing the toolbar changes no item. `invNoEventForGoneItem`: an item removed from the tree sends nothing. `invShowToolbarOnlyWithToolbar`: View > Show Toolbar is in the bar exactly while a toolbar is mounted. `invNothingAfterRetire`.
- Witnesses: `childMovedAcrossASpaceTest`; `toolbarRemovedWhileHiddenTest`; `reloadBuildsTheToolbarAgainTest`; `lastChildRemovedTest`.
- Host test: `host/tests/ToolbarItemsModelTests.swift` replays the model's traces against the delegate, restates each witness as a case of the same name, and runs a seeded walk, with the toolbar on a window that is never shown.

roc-star: this issue extends the `menus` family.

- `tests/star/menus/correctness.roc` gains a `toolbar` target. It generates a toolbar of buttons, menus and spaces with keys from arbitrary text. Every button and menu carries its `key`, and the keys appear in the declared order. One `Ui.Command` placed in the bar and in the toolbar renders the same title, icon and `enabled` value in both. Each `ToolbarStyle` and `ToolbarDisplay` tag renders a distinct word.
- `tests/star/menus/perf.roc` gains a workload: mounting a toolbar of n buttons is `Linear` in n, over 16, 32, 64, 128, 256 and 512 buttons.

## Tests

A new locator, `(toolbar-item "New Contact")`, finds a toolbar button or menu by its title, and works with `click`, `expect-disabled` and `expect-visible`. `(toolbar-menu LOC "By City")` chooses an item of a toolbar menu. A spec runs an item's action and reads the toolbar's items, so it needs no pointer, and AppKit's overflow menu never comes into it. A dump shows the `ui-toolbar` node where it sits in the tree: `(toolbar :style unified (item "New Contact") (flexible-space) (menu "Sort" :items ("By Name" "By City")))`.

`tests/apps/menus` has the specs: click a button, expect it disabled when its command is, choose from a toolbar menu, every `style` and `display`, a child that moves, an empty key and a key used twice (the fatal sentences). Contacts' spec that clicks New Contact is written by "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar".

## Documentation

- `docs/commands.adoc`, "Give an app commands and menus" (how-to) gains a step: put the same command in the window's toolbar. It quotes the fixture's code until Contacts has its toolbar, and Contacts' after.
- `docs/ui.adoc` (reference): a new "Toolbars" section after "Menus": one toolbar a window, an item's `key` and why it must be unique and stable, styles and display modes, that AppKit moves items that do not fit into an overflow menu, that the person can hide the toolbar from the View menu, that it is not customisable, and that every toolbar command should also be in the menu bar. "Builders" and "Props" gain the rows.
- `docs/architecture-views.adoc` (explanation): "The vocabulary on the wire" gains the elements, and a new "Toolbars" section after "Menus" describes the delegate, the identifiers and how the window's room is measured.
- `docs/specs.adoc` (reference): "Locators" gains `toolbar-item`, "Steps" gains `toolbar-menu`, and "Dumps" the toolbar's form.
- `models/README.md`: the inventory gains `toolbar_items`.
- Release notes: "Add `Ui.toolbar`."

## Examples

Contacts (`examples/contacts`) is the home: an address book has a list and commands on it. The feature is covered in the fixture app `tests/apps/menus`, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar". There its toolbar is unified and holds New Contact, a `Ui.Command` that is also File > New Contact, and the comment on it says that a toolbar item is a second way to a menu command. No example has a toolbar menu, so the fixture alone covers `Ui.toolbar_menu`.

This issue does not edit Contacts.

## Open questions

Should people be able to customise the toolbar? I recommend shipping it fixed. Customisation lets a person remove and reorder items, which AppKit saves under the toolbar's identifier, and the host then has to reconcile that saved order with the engine's children. It is a separate change with its own `customization : [Fixed, Customizable]` prop.

Should `style` live on `ToolbarProps` or on the window's props? I recommend here. The style means nothing without a toolbar, and "Add Ui.window to set a window's title, size limits and starting placement" stays free of it.

## References

- roc-native-windows: `platform/Ui.roc:1067-1108`, `docs/ui.adoc:467-487`.
- `NSToolbar`: https://developer.apple.com/documentation/appkit/nstoolbar
- `NSToolbarDelegate`: https://developer.apple.com/documentation/appkit/nstoolbardelegate
- `NSToolbarItem`: https://developer.apple.com/documentation/appkit/nstoolbaritem
- `NSToolbarItem.Identifier`, with `space`, `flexibleSpace` and the deprecated `separator`: https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier
- `NSMenuToolbarItem`: https://developer.apple.com/documentation/appkit/nsmenutoolbaritem
- `NSWindow.ToolbarStyle`: https://developer.apple.com/documentation/appkit/nswindow/toolbarstyle-swift.enum
- `NSToolbar.DisplayMode`: https://developer.apple.com/documentation/appkit/nstoolbar/displaymode-swift.enum
- `contentRect(forFrameRect:)`: https://developer.apple.com/documentation/appkit/nswindow/contentrect(forframerect:)
- `toggleToolbarShown(_:)`: https://developer.apple.com/documentation/appkit/nswindow/toggletoolbarshown(_:)
- Toolbars: https://developer.apple.com/design/human-interface-guidelines/toolbars
