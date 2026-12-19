---
title: Add a window toolbar with Ui.toolbar
area: menus
kind: feature
size: M
depends_on: ["Declare an app's commands and menus with Ui.menu_bar", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Toolbar.swift (new), host/app/Menus.swift, host/window/WindowHost.swift, host/window/Views.swift, host/window/Hover.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/toolbar_items.qnt (new), host/tests/ToolbarItemsModelTests.swift (new), tests/star/menus/, tests/apps/menus/, docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, models/README.md]
---

An app puts its primary commands in the window's toolbar beside the title in a unified title bar. A toolbar button takes a `Ui.Command`, sharing its title, icon, and enabled signal with the menu bar. Today windows use a plain title bar (`host/window/WindowHost.swift`) and `Bezel.Toolbar` only styles in-content buttons (`platform/Ui.roc`).

## Proposed API

```roc
## Where the toolbar sits against the title (`NSWindow.ToolbarStyle`):
## `Unified` beside it, `UnifiedCompact` beside it with tighter margins,
## `Expanded` below it, or `Automatic` for the system default.
ToolbarStyle : [Automatic, Unified, UnifiedCompact, Expanded]

## What each item shows (`NSToolbar.DisplayMode`). `Standard` leaves it to
## the system.
ToolbarDisplay : [Standard, IconOnly, IconAndLabel, LabelOnly]

## How a toolbar looks.
ToolbarProps := {
	style : ToolbarStyle ?? Automatic,
	display : ToolbarDisplay ?? Standard,
}

## The window's toolbar, holding `items` from leading to trailing. It has
## no view in the content and can sit anywhere in the window's tree.
toolbar : ToolbarProps, List(Elem(ctx)) -> Elem(ctx)

## A toolbar item's identity: non-empty, unique among keyed items in its
## toolbar, and stable across launches.
ToolbarButtonProps := { key : Str }

## A toolbar button that runs `command`, showing its icon and title.
toolbar_button : Command(ctx), ToolbarButtonProps -> Elem(ctx)

## A toolbar menu's identity, items, and look.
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

## A gap that takes leftover room, pushing following items to the trailing edge.
toolbar_flexible_space : () -> Elem(ctx)

## Pure word codecs shared with `Ui.toolbar` and `tests/star/menus/`.
encode_toolbar_style : ToolbarStyle -> Str
decode_toolbar_style : Str -> Try(ToolbarStyle, [UnknownToolbarStyle(Str)])
encode_toolbar_display : ToolbarDisplay -> Str
decode_toolbar_display : Str -> Try(ToolbarDisplay, [UnknownToolbarDisplay(Str)])
```

```roc
new_contact : Ui.Command(_)
new_contact = { title: "New Contact", on_run: add_contact, key: Key(Ui.command_key("n")), icon: Symbol("plus") }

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

`Ui.toolbar`, `Ui.toolbar_button`, and `key` carry over from `roc-native-windows`, where `toolbar` is an in-content control (`roc-native-windows/platform/Ui.roc`), adapted to `NSToolbar`: buttons take `Ui.Command`, `ToolbarProps.label` is removed, `toolbar_separator` is replaced by spaces (AppKit's separator item is deprecated), and `toolbar_menu` wraps `NSMenuToolbarItem`.

## Host work

All five elements have no content view (`makeView` returns `nil`, `shownNode` returns `nil` in `host/window/Hover.swift`). Mounting more than one `ui-toolbar` in one window, mounting a toolbar item outside `ui-toolbar`, or mounting a non-toolbar element inside `ui-toolbar` is a `fatal` error:

| Element | Attributes | Listener | AppKit |
|---|---|---|---|
| `ui-toolbar` | `style`, `display` | none | `NSToolbar`, `NSWindow.toolbarStyle` |
| `ui-toolbar-item` | `key`, `title`, `icon`, `enabled` | `select` | `NSToolbarItem` |
| `ui-toolbar-menu` | `key`, `title`, `icon`, `enabled`; one `ui-menu` child | none | `NSMenuToolbarItem` |
| `ui-toolbar-space`, `ui-toolbar-flexible-space` | none | none | `.space` and `.flexibleSpace` |

`host/window/Toolbar.swift` implements `NSToolbarDelegate` per `WindowHost`:

- Keys and uniqueness: each `ui-toolbar-item` and `ui-toolbar-menu` requires a non-empty `key` unique within its toolbar; an empty or duplicate `key` stops with `fatal` naming it. Multiple `ui-toolbar-space` and `ui-toolbar-flexible-space` items are allowed (mapping to AppKit's repeatable `.space` and `.flexibleSpace` identifiers).
- Reconciliation and overflow: `allowsUserCustomization = false` and `autosavesConfiguration = false`. Batch mutations (`INST`, `MOVE`, `REMOVE`, `CLEAR`) mark the toolbar dirty; at the end of `apply`, the delegate reconciles `NSToolbar.items` to match the children in order via `insertItem(withItemIdentifier:at:)` and `removeItem(at:)`. AppKit moves overflowing items automatically into its overflow menu, preserving labels and actions.
- Validation and action safety: `autovalidates = false` with `isEnabled` driven by `enabled`. When clicked, the `@MainActor` target verifies the item node is still mounted, enabled, and its window has no attached sheet/alert before calling `Host.send` (entering `TurnQueue` if `applying` is true). `NSMenuToolbarItem` uses the menu mirror from `host/app/Menus.swift` with key equivalents omitted.
- Window room and View menu: `window.contentRect(forFrameRect:)` in `WindowHost.windowRoom()` automatically excludes toolbar height. While a toolbar is mounted on the key window, View > Show Toolbar (`toggleToolbarShown:`, `Option-Command-T`) is enabled by AppKit.
- Reload: `Host.retire()` detaches `window.toolbar = nil` before creating the fresh `Host`.

Catalog (`host/interfaces.json`, `host/PROVENANCE.md`): add `_OBJC_CLASS_$_NSToolbar`, `_OBJC_CLASS_$_NSToolbarItem`, `_OBJC_CLASS_$_NSMenuToolbarItem`, `_NSToolbarSpaceItemIdentifier`, and `_NSToolbarFlexibleSpaceItemIdentifier` under `AppKit`, each cited from `developer.apple.com/documentation/appkit` (verified by the build audit). `NSWindow.toolbarStyle` requires macOS 11+, well within the macOS 15 floor.

## Modelling

Quint: `models/toolbar_items.qnt` (`module toolbar_items_rules` with `const` bounds and `module toolbar_items`, replay only on `@MainActor`) models the `NSToolbarDelegate`.

- State: engine children keys in order, `NSToolbar` item identifiers in order, `mounted` flag, `hidden` (user toggled Show Toolbar), `hasSheet` flag, and sent events.
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `mountToolbar`, `insertChild`, `moveChild`, `removeChild`, `removeToolbar`, `toggleToolbarShown`, `itemPressed`, `retire`.
- Invariants (`allInvariants`): `invItemsMatchChildren`, `invKeysUnique` (for keyed items; spaces may repeat), `invHidingKeepsItems`, `invNoEventForGoneItem`, `invShowToolbarOnlyWithToolbar`, `invNothingAfterRetire`.
- Witnesses: `childMovedAcrossASpaceTest`, `toolbarRemovedWhileHiddenTest`, `reloadBuildsTheToolbarAgainTest`, `lastChildRemovedTest`.
- Host test: `host/tests/ToolbarItemsModelTests.swift` replays generated traces and all four witnesses against `ToolbarDelegate` on an unshown window, plus a seeded walk.

roc-star: extends `tests/star/menus/`:

- `correctness.roc` (`toolbar` target): generates toolbars of buttons, menus, and spaces over arbitrary text keys, verifying child order, command property parity between menu bar and toolbar, and round-trips for `ToolbarStyle` / `ToolbarDisplay` codecs (with negative failures on unknown words).
- `perf.roc`: mounting a toolbar of `n` buttons is `Linear` over 16, 32, 64, 128, 256, and 512 buttons.

## Tests

- `(toolbar-item "New Contact")` locator (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`) matches toolbar buttons/menus by title (`click`, `expect-disabled`, `expect-visible`), and `(toolbar-menu LOC "By City")` triggers a toolbar menu item.
- `Host.dumpWindow()` (`host/driver/Dump.swift`) prints `(toolbar :style unified (item "New Contact") (flexible-space) (menu "Sort" :items ("By Name" "By City")))`.
- `tests/apps/menus`: button click, disabled state, toolbar menu selection, all `style`/`display` values, moving children across spaces, multiple spaces, and `fatal` on empty/duplicate keys or multiple toolbars.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented happy and negative `expect`s for `ToolbarStyle`, `ToolbarDisplay`, and builders.

## Documentation

- `docs/commands.adoc`, "Give an app commands and menus" (how-to): adds a toolbar step sharing a `Ui.Command`.
- `docs/ui.adoc`, new "Toolbars" section after "Menus" (reference): one toolbar per window, unique stable `key`, styles, display modes, overflow menu, View > Show Toolbar, fixed customization, and menu-bar parity. Add `toolbar`, `toolbar_button`, `toolbar_menu`, `toolbar_space`, `toolbar_flexible_space`, `ToolbarStyle`, `ToolbarDisplay` to `docs/search-config.tsv`.
- `docs/architecture-views.adoc`: "The vocabulary on the wire" and new "Toolbars" section (`NSToolbarDelegate`, identifier sync, `contentRect(forFrameRect:)`).
- `docs/specs.adoc`: `toolbar-item`, `toolbar-menu`, and toolbar dump form.
- `docs/conventions.adoc` and `models/README.md`: add `toolbar_items`.
- Release notes: "Add `Ui.toolbar`."

## Examples

Tested in `tests/apps/menus` here. Contacts (`examples/contacts`) adopts `Ui.toolbar` in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar".

## Decisions

User customization stays disabled (`allowsUserCustomization = false`) because AppKit saves user-reordered items under toolbar identifiers, conflicting with declarative child lists; `customization : [Fixed, Customizable]` can be added later. `style` stays on `ToolbarProps` because `ToolbarStyle` has no meaning without a toolbar, keeping `WindowProps` clean.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `ToolbarStyle`, `ToolbarDisplay`, `ToolbarProps`, `ToolbarButtonProps`, `ToolbarMenuProps`, `toolbar`, `toolbar_button`, `toolbar_menu`, `toolbar_space`, `toolbar_flexible_space`, and pure codecs with `##`-documented happy and negative `expect`s.
- [ ] `host/window/Toolbar.swift` implements `NSToolbarDelegate`, enforces unique non-empty keys (allowing multiple spaces), reconciles batch tree changes, guards clicks on mounted/enabled/no-sheet state, integrates with `WindowHost.windowRoom()`, detaches on `reload()`, and stops `fatal` on invalid structure/keys.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add the 5 `AppKit` toolbar symbols from Apple documentation without reading SDK `.tbd`s or headers.
- [ ] `models/toolbar_items.qnt` passes `quint test` and `quint run --mbt` (all 6 invariants and 4 witnesses); `host/tests/ToolbarItemsModelTests.swift` passes trace replay, witnesses, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/menus/{correctness,perf}.roc` (`Linear` up to 512 buttons), `(toolbar-item ...)`, `(toolbar-menu ...)`, `tests/apps/menus` specs, `docs/`, `docs/search-config.tsv`, `blueprint run check`, and `blueprint run docs` pass.

## References

- `roc-native-windows`: `platform/Ui.roc`, `docs/ui.adoc` (toolbar).
- `NSToolbar`, `NSToolbarDelegate`, `NSToolbarItem`, `NSMenuToolbarItem`, `NSWindow.ToolbarStyle`, `NSToolbar.DisplayMode`: https://developer.apple.com/documentation/appkit/nstoolbar
- Human Interface Guidelines, Toolbars: https://developer.apple.com/design/human-interface-guidelines/toolbars
