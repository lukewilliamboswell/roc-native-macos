---
title: Give every app the standard App, File, Edit, View, Window and Help menus
area: menus
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/App.swift, host/Menus.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, tests/star/spec/, tests/apps/menus (new), docs/ui.adoc, docs/specs.adoc, docs/develop.adoc, docs/tool.adoc, docs/architecture-views.adoc, docs/architecture.adoc]
---

Every app gets the menu bar a Mac user expects without declaring anything: Cut, Copy, Paste, Select All and Undo work in a `Ui.text_field` and a `Ui.text_area`, Command-H hides the app, Command-W closes the window, Command-M minimises it, and the About panel opens. Today the host builds one untitled menu that holds Quit and, in a bare program, Reload (`host/App.swift:130-139`). With no Edit menu, Command-C, Command-V, Command-X, Command-A and Command-Z do nothing in a text field: AppKit looks for a key equivalent in the key window's views and then in the menu bar, and neither holds one. `docs/apps.adoc:257` says the copyright is shown in the About panel, and nothing opens that panel.

## Host work

A new `host/Menus.swift` builds the bar, and `Main.main` calls it in place of the lines that build today's menu (`host/App.swift:130-139`). The menus and items, in order:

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

*name* is the bundle's `CFBundleName`, or the process name in a bare program, which is what the window's title uses today (`host/App.swift:29`).

Every item but Reload has no target, so AppKit finds the object that answers it in the responder chain and enables the item only while one does. Copy is enabled while text is selected, Undo while the focused text view has something to undo, and Close Window while a window is key. The host writes no validation code for these.

The host assigns `NSApp.servicesMenu`, `NSApp.windowsMenu` and `NSApp.helpMenu`. AppKit then fills the Services submenu, lists the app's windows in the Window menu, and puts its search field in the Help menu. The Human Interface Guidelines say the system adds Start Dictation and Emoji & Symbols at the bottom of the Edit menu itself.

Reload moves from the first menu to View, where a browser has it. It keeps its rule: a bare program offers it and an app bundle does not (`host/App.swift:89-91`).

All of this runs on the AppKit main thread before `app.run()`. Only Reload enters Roc, as it does today (`host/App.swift:76-85`).

`NSMenu` and `NSMenuItem` are already in the catalog (`host/interfaces.json:1968`, `host/interfaces.json:1972`). The actions are selectors, which the linker does not resolve, so no catalog change is expected. The build's audit confirms it.

The titles are English. They are localised when the platform has localisation.

## Modelling

Quint: none. This issue adds no host state machine. The bar is built once before the run loop starts, none of its items changes afterwards, and enabling is AppKit's.

roc-star: the Roc this adds is the `expect-menu-bar` expectation in `cli/Spec.roc`. It extends the `spec` family that "Check pure Roc with roc-star correctness and performance suites" starts.

- `tests/star/spec/correctness.roc` gains a `menu-bar expectation` target. It generates a bar: up to eight menus, items with and without a `:key`, separators, submenus three deep, and titles that hold quotes, backslashes and line breaks. The bar in canonical text (`cli/Spec.roc:1686`) parses back to the same tree. A spec holding `(expect-menu-bar _)` that `Spec.update` fills from a run parses again, and `Spec.judge` then reports nothing for that run. A run whose bar differs in one title is always reported.
- `tests/star/spec/perf.roc` gains a workload: judging an `expect-menu-bar` is `Linear` in the bar's items, over 64, 128, 256, 512, 1,024 and 2,048 items.

## Tests

A new expectation, `(expect-menu-bar TREE)`, compares the menu bar as an S-expression, and `roc macos.roc test --update` rewrites it as it rewrites `expect-dump`. The host prints the bar from a new observation step beside `dump` (`host/Spec.swift:305-308`):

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

Keys print in the words the `press` step reads (`host/Script.swift:27-40`). The spec reads the menus the host built, so it needs no keyboard focus and no system service. Items AppKit adds itself (the Services entries, the window list, Start Dictation) are left out, so the bar is the same on every Mac and every macOS release. `tests/apps/menus/tests/specs/menu-bar.scm` expects the whole bar, with the fixture's name where the bar above has Counter's.

A spec cannot type Command-C into a field, because a driven run never takes keyboard focus (`host/App.swift:44-46`). The pull request lists a check by hand of Copy, Paste and Undo in Music's preset name field and its preset text area (`examples/starter/src/Editor.roc:38`, `examples/starter/src/Editor.roc:66`).

`cli/Spec.roc` and `cli/SpecRun.roc` change, with `expect`s for the expectation's forms, and their copies under `scripts/src/` follow.

## Documentation

- `docs/ui.adoc` (reference): "Keys" drops "Menus and their key equivalents are not built yet". A new "Menus" section after it holds a table of the standard menus, their items and keys, and says an item is enabled while something in the window can answer it and that the titles are English.
- `docs/specs.adoc`: "Expectations" (reference) gains the `expect-menu-bar` row. "Dumps" (reference) gains the bar's form, what it leaves out, and that `--update` rewrites it. `docs/develop.adoc`, "Reload as you save" (how-to) says Reload is in the View menu. `docs/tool.adoc`, "`macos.json`" (reference) says `name` is the name in the App menu's items and that App > About opens the panel that shows `copyright`.
- `docs/architecture-views.adoc` (explanation): "Keys" loses its sentence that menus are not done and points at `host/Menus.swift`. `docs/architecture.adoc`, "Boot and lifecycle" says the bar is built before the run loop starts.
- Release notes: "Every app has the standard App, File, Edit, View, Window and Help menus, so Cut, Copy, Paste, Select All and Undo work in text. Reload moved to the View menu."

## Examples

All nine apps get the bar, and none changes its code. The spec that pins it runs in the fixture app `tests/apps/menus`, which this issue creates, laid out as an example is. Counter (`examples/counter`) records no menu spec. The spec's comments say which items are the system's and where an app's own items will appear, which is what a reader learns from it. Music (`examples/starter`), To-Do (`examples/todos`) and Contacts (`examples/contacts`) are where the change shows: Copy, Paste and Undo start working in their text fields.

No `README.md` changes. An app's own keys are listed in its row of the manual's examples table (`docs/examples.adoc`), and the standard ones in the manual's "Menus" section.

## Open questions

Should Enter Full Screen ship here? I recommend yes. The window is resizable (`host/App.swift:26`), AppKit disables the item for a window that cannot go full screen, and the window work can restrict it later through the window's collection behaviour.

## References

- roc-native-windows has no system menu bar. Its nearest feature is the in-window `Dashboard.menu_bar` (`platform/Dashboard.roc:1256-1277`).
- The path of key events, and key equivalents: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/EventArchitecture/EventArchitecture.html
- Automatic menu enabling: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- The menu bar, its standard menus and their order: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- Standard keyboard shortcuts: https://developer.apple.com/design/human-interface-guidelines/keyboards
- `NSApplication.helpMenu`: https://developer.apple.com/documentation/appkit/nsapplication/helpmenu
- `NSApplication.windowsMenu`: https://developer.apple.com/documentation/appkit/nsapplication/windowsmenu
- `NSApplication.servicesMenu`: https://developer.apple.com/documentation/appkit/nsapplication/servicesmenu
- Undo in AppKit: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/UndoArchitecture/Articles/AppKitUndo.html
- `toggleFullScreen(_:)`: https://developer.apple.com/documentation/appkit/nswindow/togglefullscreen(_:)
