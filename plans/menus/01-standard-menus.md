---
title: Give every app the standard App, File, Edit, View, Window and Help menus
area: menus
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/app/App.swift, host/app/Menus.swift (new), host/driver/Dump.swift, host/driver/Spec.swift, host/driver/Script.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, tests/star/spec/, tests/apps/menus (new), docs/ui.adoc, docs/specs.adoc, docs/develop.adoc, docs/tool.adoc, docs/architecture-views.adoc, docs/architecture.adoc]
---

Every app gets the menu bar a Mac user expects without declaring anything: Cut, Copy, Paste, Select All and Undo work in a `Ui.text_field` and a `Ui.text_area`, Command-H hides the app, Command-W closes the window, Command-M minimises it, and the About panel opens. Today `Main.main` in `host/app/App.swift` builds one untitled menu that holds Quit and, in a bare program, Reload. With no Edit menu, Command-C, Command-V, Command-X, Command-A and Command-Z do nothing in a text field: AppKit looks for a key equivalent in the key window's views and then in the menu bar, and neither holds one. `docs/tool.adoc` ("`macos.json`") says the copyright is shown in the About panel, and nothing opens that panel.

## Proposed API

No author-facing Roc API changes. The spec grammar (`cli/Spec.roc` and `cli/SpecRun.roc`) gains `(expect-menu-bar TREE)` and a typed AST for matching and updating menu trees:

```roc
## Whether a menu item can be chosen.
MenuEnabled : [Enabled, Disabled]

## Whether a menu item shows a checkmark.
MenuChecked : [NotCheckable, Checked, Unchecked]

## Key equivalent attached to a menu item, normalized as lowercase
## modifier names (`cmd`, `ctrl`, `opt`, `shift`) plus the key name.
MenuKey : [NoKey, Key(Str)]

## One node in a dumped or expected menu bar.
MenuNode : [
	Menu({ title : Str, items : List(MenuNode) }),
	Item({ title : Str, key : MenuKey, enabled : MenuEnabled, checked : MenuChecked }),
	Separator,
]

## Parse a `(menu-bar ...)` S-expression into a list of top-level menus.
parse_menu_bar : Spec.Sx -> Try(List(MenuNode), Spec.Problem)

## Normalize key equivalent words (`alt` -> `opt`, sorted modifiers,
## lowercase ASCII letter keys) so `opt+cmd+h` matches `cmd+alt+h`.
normalize_menu_key : Str -> Try(Str, [EmptyKey, UnknownModifier(Str), MissingKeyName])

## Render a menu bar tree in canonical S-expression text.
canonical_menu_bar : List(MenuNode) -> Str
```

`MenuEnabled`, `MenuChecked`, and `MenuKey` use closed tags instead of `Bool` flags or optionals. Nesting beyond 16 submenu levels fails parsing with a `Spec.Problem` naming the depth limit so malformed specs cannot overflow the stack.

## Host work

A new `host/app/Menus.swift` builds the bar, and `Main.main` calls `Menus.buildStandardBar(delegate:)` unconditionally on `@MainActor` before `app.run()`, replacing the inline menu setup in `host/app/App.swift`. This populates `NSApp.mainMenu` for `.accessory` menu bar apps as well as `.regular` apps: even when macOS hides an `.accessory` app's visible menu bar, AppKit still routes key equivalents through `NSApp.mainMenu`, so standard Edit shortcuts (`⌘C`, `⌘V`, `⌘X`, `⌘A`, `⌘Z`) work inside menu-bar windows and popovers. The menus and items, in order:

| Menu | Item | Key | Action |
|---|---|---|---|
| App | About *name* | | `orderFrontStandardAboutPanel:` |
| App | Services (a submenu) | | `NSApplication.servicesMenu` |
| App | Hide *name* | Command-H | `hide:` |
| App | Hide Others | Option-Command-H | `hideOtherApplications:` |
| App | Show All | | `unhideAllApplications:` |
| App | Quit *name* | Command-Q | `terminate:` |
| File | Close Window | Command-W | `performClose:` |
| Edit | Undo | Command-Z | `undo:` |
| Edit | Redo | Shift-Command-Z | `redo:` |
| Edit | Cut | Command-X | `cut:` |
| Edit | Copy | Command-C | `copy:` |
| Edit | Paste | Command-V | `paste:` |
| Edit | Delete | | `delete:` |
| Edit | Select All | Command-A | `selectAll:` |
| View | Reload (a bare program only) | Command-R | `AppDelegate.reloadEngine(_:)` |
| View | Enter Full Screen | Control-Command-F | `toggleFullScreen:` |
| Window | Minimize | Command-M | `performMiniaturize:` |
| Window | Zoom | | `performZoom:` |
| Window | Bring All to Front | | `arrangeInFront:` |
| Help | (the system's search field) | | `NSApplication.helpMenu` |

Separators follow the Human Interface Guidelines' groups: after About, around Services, before Quit, after Redo, before Bring All to Front.

*name* is the bundle's `CFBundleName`, or the process name in a bare program, matching the window title fallback in `host/app/App.swift`.

Every item except Reload has `target = nil`, so AppKit walks the responder chain and enables the item only while an object responds to its selector. Copy is enabled while text is selected, Undo while the focused text view has an undo action, and Close Window while a window is key. The host writes no validation code for these.

The host assigns `NSApp.servicesMenu`, `NSApp.windowsMenu`, and `NSApp.helpMenu` (`Main.main` in `host/app/App.swift`). AppKit populates the Services submenu, lists open windows in Window, and places its search field in Help. macOS also inserts Start Dictation and Emoji & Symbols at the bottom of Edit.

Reload moves from the first menu to View, keeping its rule (`AppDelegate.reloads` in `host/app/App.swift`): offered in a bare development program and omitted in an `.app` bundle.

All of this runs on the AppKit main thread (`@MainActor`) once before `app.run()`, and no item mutates after startup. Only Reload enters Roc (`AppDelegate.reloadEngine(_:)`).

`NSMenu` and `NSMenuItem` are already in `host/interfaces.json`. The item actions are Objective-C selectors, which the linker does not resolve, so no catalog change is needed (verified by the build audit).

The item titles are English. Localisation will translate them when the platform gains localisation support.

## Modelling

Quint: none. The menu bar is built once on `@MainActor` before `app.run()`, none of its items changes afterwards, and enabling is handled by AppKit. Dynamic menu mirroring arrives in `models/menu_mirror.qnt` with `Ui.menu_bar`.

roc-star: the Roc this adds is `expect-menu-bar` and `normalize_menu_key` in `cli/Spec.roc`. It extends the `spec` family started by "Check pure Roc with roc-star correctness and performance suites".

- `tests/star/spec/correctness.roc` gains a `menu-bar expectation` target. It generates a bar: up to eight menus, items with and without a `:key`, separators, submenus up to three deep, and titles containing quotes, backslashes, and line breaks. The bar in `canonical_menu_bar` text parses back to the same `List(MenuNode)`. A spec holding `(expect-menu-bar _)` that `Spec.update` fills from a run parses again, and `SpecRun.judge` then reports nothing for that run. A run whose bar differs in one title, modifier, or enabled/checked state is always reported, and malformed trees (nesting deeper than 16, unknown attributes, unknown modifier words in `:key`) return `Err` without crashing.
- `tests/star/spec/perf.roc` gains a workload: judging an `expect-menu-bar` is `Linear` in the bar's items, over 64, 128, 256, 512, 1,024, and 2,048 items.

## Tests

`(expect-menu-bar TREE)` compares the menu bar as an S-expression, and `macos.roc test --update` rewrites it like `expect-dump`. The host prints the bar from a new observation step beside `dump` in `host/driver/Spec.swift` and `host/driver/Dump.swift`:

```scheme
(expect-menu-bar (menu-bar
  (menu "Counter"
    (item "About Counter")
    (separator)
    (menu "Services")
    (separator)
    (item "Hide Counter" :key "cmd+h")
    (item "Hide Others" :key "cmd+opt+h")
    (item "Show All")
    (separator)
    (item "Quit Counter" :key "cmd+q"))
  (menu "File" (item "Close Window" :key "cmd+w"))
  …))
```

Keys print in the modifier words `press` reads (`Host.press(_:)` in `host/driver/Script.swift`). The spec reads the menu bar the host built, so it needs no keyboard focus and no system service. Items AppKit injects itself (Services entries, the window list in Window, Start Dictation, Emoji & Symbols) are excluded by checking host-owned items (matching the menu tree recorded at build time or skipping system-tagged items), so the output is deterministic across macOS releases. `tests/apps/menus/tests/specs/menu-bar.scm` expects the full standard bar for that fixture.

A spec cannot type Command-C into a field directly because a driven run never takes keyboard focus (`Settings.current.screen` / `HostWindow` in `host/app/App.swift`). The PR checklist records a manual check of Copy, Paste, and Undo in Music's preset name field and preset text area (`examples/starter/src/Editor.roc`).

`cli/Spec.roc` and `cli/SpecRun.roc` gain `expect`s (with `##` doc comments) for valid trees, key normalization, `--update` rewriting, and negative parser cases (missing quotes, unknown modifier, excess depth), and their byte-identical copies under `scripts/src/` follow.

## Documentation

- `docs/ui.adoc` (reference): "Keys" drops "Menus and their key equivalents are not built yet". A new "Menus" section after it holds a table of the standard menus, their items, and keys, and states that an item is enabled while a responder in the window answers it and that titles are English.
- `docs/specs.adoc`: "Expectations" (reference) gains `expect-menu-bar`. "Dumps" (reference) documents the `menu-bar` form, what system-injected items it excludes, and `--update` rewriting. `docs/develop.adoc`, "Reload as you save" (how-to) states that Reload lives in the View menu. `docs/tool.adoc`, "`macos.json`" (reference) states that `name` appears in the App menu's items and App > About opens the panel showing `copyright`.
- `docs/architecture-views.adoc` (explanation): "Keys" drops the note that menus are unbuilt and points at `host/app/Menus.swift`. `docs/architecture.adoc`, "Boot and lifecycle" states that `Menus.buildStandardBar` builds `NSApp.mainMenu` on `@MainActor` before `app.run()` for both `.regular` and `.accessory` apps so Edit shortcuts stay active in menu-bar windows and popovers.
- Release notes: "Every app has the standard App, File, Edit, View, Window and Help menus, so Cut, Copy, Paste, Select All and Undo work in text. Reload moved to the View menu."

## Examples

All nine apps get the standard menu bar with no source changes. The spec pinning it lives in the new fixture app `tests/apps/menus`, laid out like an example (`logic/`, `tests/star/`, `macos.json`, `assets/icon.png`). Counter (`examples/counter`) records no menu spec. The fixture spec's comments note which items come from the system and where app-declared items later appear. Music (`examples/starter`), To-Do (`examples/todos`), and Contacts (`examples/contacts`) gain Cut, Copy, Paste, Select All, and Undo in their text fields.

No `README.md` changes. An app's own keys appear in its row of `docs/examples.adoc`, and standard shortcuts live in `docs/ui.adoc` ("Menus").

## Decisions

Enter Full Screen (`toggleFullScreen:`, `Control-Command-F`) ships in the View menu immediately. Resizable windows allow full screen, AppKit disables the item automatically when a window cannot enter full screen, and the window state work later sets `.fullScreenNone` for `FixedSize` windows. `Menus.buildStandardBar` builds `NSApp.mainMenu` for `.accessory` menu bar apps as well as `.regular` apps because AppKit routes standard Edit key equivalents (`⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z`) through `NSApp.mainMenu` even when the menu bar is hidden, keeping text editing working in menu-bar windows and popovers.

## Acceptance Criteria

- [ ] `host/app/Menus.swift` builds `NSApp.mainMenu` with the App, File, Edit, View, Window, and Help menus on `@MainActor` before `app.run()` for both `.regular` and `.accessory` activation policies (so standard Edit shortcuts `⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z` work inside menu-bar windows and popovers), places `Reload` (`Command-R`) in View only when `AppDelegate.reloads` is true, and assigns `NSApp.servicesMenu`, `NSApp.windowsMenu`, and `NSApp.helpMenu`.
- [ ] `cli/Spec.roc` and `cli/SpecRun.roc` (copied byte-identically to `scripts/src/`) implement `MenuNode` (`MenuEnabled`, `MenuChecked`, `MenuKey`), `parse_menu_bar`, `normalize_menu_key`, `canonical_menu_bar`, and `(expect-menu-bar TREE)` judging + `--update` rewriting, rejecting depth `> 16` and unknown modifiers, with `##`-documented happy and negative `expect`s.
- [ ] `host/driver/Spec.swift` and `host/driver/Dump.swift` dump host-built menu items while omitting AppKit-injected items (Services, window list, Start Dictation, Emoji & Symbols).
- [ ] `tests/star/spec/correctness.roc` (`menu-bar expectation`) and `tests/star/spec/perf.roc` (`Linear` over 64..2,048 items) pass; `tests/apps/menus/tests/specs/menu-bar.scm` passes.
- [ ] `docs/ui.adoc`, `docs/specs.adoc`, `docs/develop.adoc`, `docs/tool.adoc`, `docs/architecture-views.adoc`, and `docs/architecture.adoc` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- roc-native-windows precedent: no system menu bar; nearest feature is in-window `Dashboard.menu_bar` (`roc-native-windows/platform/Dashboard.roc`).
- Event Architecture (key events and key equivalents): https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/EventArchitecture/EventArchitecture.html
- Automatic menu enabling: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- Human Interface Guidelines, The menu bar: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- Human Interface Guidelines, Standard keyboard shortcuts: https://developer.apple.com/design/human-interface-guidelines/keyboards
- `NSApplication.helpMenu`: https://developer.apple.com/documentation/appkit/nsapplication/helpmenu
- `NSApplication.windowsMenu`: https://developer.apple.com/documentation/appkit/nsapplication/windowsmenu
- `NSApplication.servicesMenu`: https://developer.apple.com/documentation/appkit/nsapplication/servicesmenu
- Undo in AppKit: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/UndoArchitecture/Articles/AppKitUndo.html
- `NSWindow.toggleFullScreen(_:)`: https://developer.apple.com/documentation/appkit/nswindow/togglefullscreen(_:)
