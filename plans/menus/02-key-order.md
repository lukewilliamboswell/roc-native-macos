---
title: Match a key against the focused element, the menu bar, then Ui.shortcut
area: menus
kind: refactor
size: M
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/Keys.swift, host/Host.swift, host/Script.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/key_dispatch.qnt (new), host/tests/KeyDispatchModelTests.swift (new), tests/star/spec/, examples/starter, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/README.md]
---

A menu item's key equivalent always reaches its item unless the focused control declared that key for itself, and a `Ui.shortcut` hears only the keys no menu item has. Today the host's local monitor offers every key event to the engine's keymaps before AppKit sees it (`host/Host.swift:146-149`). `deliverKey` tries the elements at and above the focused view, then the document handlers, and a heard `prevent` entry swallows the event (`host/Keys.swift:155-182`). So `Ui.shortcut([Ui.command("q")], …)` takes Command-Q from Quit, and the same would happen to any menu item an app declares.

## Host work

The monitor matches a key-down in this order and stops at the first that hears it:

1. The element keymaps: the nearest element at or above the focused view whose keymap hears the key, as today.
2. The menu bar: `NSApp.mainMenu?.performKeyEquivalent(with: event)`. When it answers true the monitor returns `nil`, so the event goes no further. A key with neither Command nor Control skips this step while text entry has focus, so a menu item on Space never takes a typed space.
3. The document handlers (`Ui.shortcut`, `Engine.on_document_key`), most recently mounted first, as today.
4. AppKit: the monitor returns the event, and text entry, the key view loop and the default button get it.

A control that declares a keymap asked for those keys while it has focus, so it goes first. Menu items are the app's commands and a Mac user expects their keys to hold everywhere else. `Ui.shortcut` stays for keys that belong in no menu, such as Escape or an arrow key.

`deliverKey` splits into `hearInElements` for step 1 and `hearInDocument` for step 3, with a new `hearInMenu` between them, and `Host.key(_:)` calls the three in order (`host/Keys.swift:129-150`). An element entry that hears a key and keeps its default ends the matching: the event goes to AppKit, as it does today. A key-up skips step 2. The whole order runs on the AppKit main thread inside the monitor, and each handler heard is one engine turn, as today.

The spec's `press` step calls `deliverKey` directly (`host/Script.swift:43-44`). It moves to the same ordered function. In a driven run step 2 skips the system's standard items, because a spec that pressed Command-Q would end itself. It consults the app's declared items once "Declare an app's commands and menus with Ui.menu_bar" lands.

The spec grammar gains a chord. `cli/Spec.roc` reads the words `press` takes (`cmd+shift+n`) into a value itself. Today it passes the text on unread (`cli/Spec.roc:755`) and the host answers an unknown modifier when the step runs (`host/Script.swift:29-40`). A `press` with an unknown modifier then fails when the spec is read, on any system, and the `:key` values of `expect-menu-bar` are compared as chords, so `opt+cmd+h` and `cmd+alt+h` are equal.

A document chord that a menu item also has can never be heard while that item is enabled. When a document handler mounts with such a chord, the host says so once on standard error, in one sentence that names the chord and the item.

The monitor is per `Host` and filters on its one window (`host/Host.swift:147`). The work that adds more windows has to route by `event.window`; this change keeps the filter.

"Stop plain-key shortcuts taking keys from the focused control" changes step 3 for keys without Command: it moves them behind AppKit's responder chain. The two changes edit the same function and fit together, with Command chords keeping the order above.

No catalog change: `NSMenu` is already linked (`host/interfaces.json:1968`).

## Modelling

Quint: `models/key_dispatch.qnt` models who hears a key, replay only: every transition is on the main thread. It depends on "Check host state machines with Quint models in the gate".

- State: three nodes in a line from the focused view up to the root, each with or without a keymap; whether the focused view is text entry; the menu items, each with a chord, an enabled flag and whether it is the system's; the document handlers in mount order; whether the run is driven by a spec; and for the last key, which handler ran and whether AppKit got the event. Four chords are enough: Command-N, Command-Q, Space and Escape.
- Actions, named as the host's functions: `key` (a key-down or key-up from the monitor, which calls `hearInElements`, `hearInMenu` and `hearInDocument` in order), `press` (the spec step), `setKeymap` (property 4 or 5 arrives for a node), `listen` (a document handler mounts, `host/Host.swift:353`), `forget` (a node goes, `host/Host.swift:508-521`), `focus`, and `setEnabled` (AppKit's validation of an item changes).
- Invariants. `invAtMostOneHandler`: a key runs at most one of an element handler, a menu item's action and a document handler. `invOneOutcome`: every key ends as exactly one of prevented by a keymap, taken by a menu item, and passed to AppKit. `invMenuItemOnce`: an item's action runs at most once for a key, so the menu step and AppKit never both perform it. `invFocusedKeymapFirst`: when a keymap at or above the focused view hears a key, the menu step performs nothing. `invMenuBeforeDocument`: a document handler never hears a chord an enabled item has. `invMenuNeverTakesTypedText`: the menu step performs nothing for a key with neither Command nor Control while text entry has focus. `invNothingAfterForget`: a forgotten node's handler is never sent a key. `invPressSkipsSystemItems`: `press` never performs a system item.
- Witnesses: `shortcutShadowedByMenuItemTest`; `disabledItemLetsShortcutHearTest`; `focusedKeymapBeatsMenuItemTest`; `spaceInTextFieldIsTypedTest`; `keptDefaultReachesAppKitTest`, where an element entry that keeps the default hears Command-Q and AppKit then quits; `pressSkipsQuitTest`.
- Host test: `host/tests/KeyDispatchModelTests.swift` replays the model's traces against the three functions, restates each witness as a case of the same name, and runs a seeded walk. They take the focused node, the text-entry flag and the menu as arguments, as `deliverKey` takes `target` and `inText` today (`host/Keys.swift:155`), so the test builds an `NSMenu` and a few nodes and needs no key window.

roc-star: the Roc this adds is the chord in `cli/Spec.roc`. It extends the `spec` family of "Check pure Roc with roc-star correctness and performance suites".

- `tests/star/spec/correctness.roc` gains a `chord words` target over generated text: modifier words in any order, with repeats, either spelling of Option, a key from a pool of letters in both cases, digits, punctuation, named keys and a multi-byte character, and arbitrary bytes besides. Reading a chord answers a chord or a problem for any text and never crashes. A chord printed and read again is the same chord. Two texts that differ only in the order or repetition of modifiers, in `alt` for `opt`, or in the case of a single ASCII letter read as equal chords, and texts that differ in a modifier or in the key never do. An unknown modifier is always a problem that names the word.
- `tests/star/spec/perf.roc` gains a workload: a spec of n `press` steps parses in `Linear` time, over 64, 128, 256, 512, 1,024 and 2,048 steps.

## Tests

The existing specs that use `press` stay as they are: the examples declare Command-N, Command-K, Command-L and two arrow keys, and no standard item has those. A spec simulates a key by calling the ordered function with no focused node, so it needs no keyboard focus. The order between a menu item and a `Ui.shortcut` on one chord is checked by a spec in "Declare an app's commands and menus with Ui.menu_bar", the first change that lets a spec reach a menu item. Until then the model's host test covers it, and the pull request lists a check by hand: an app with `Ui.shortcut([Ui.command("q")], …)` quits on Command-Q and prints the shadowing sentence.

`cli/Spec.roc` gains `expect`s for a chord's forms and for the sentence an unknown modifier fails with, and its copy under `scripts/src/` follows.

## Documentation

- `docs/ui.adoc`, "Keys" (reference): the order a key is matched in, that a key with a menu item belongs to the menu, that a plain key's menu item waits while text is being typed, and that `Ui.shortcut` is for keys that belong in no menu.
- `docs/architecture-views.adoc`, "Keys" (explanation): the four steps, the three functions, what a driven run skips, and the sentence printed for a shadowed document chord. A Mermaid flowchart shows the order: focused keymaps, the menu bar with its branch for a plain key in text, document handlers, AppKit.
- `docs/specs.adoc`, "Steps" (reference): `press` names its modifiers in any order, and an unknown one fails when the spec is read.
- `models/README.md`: the inventory gains `key_dispatch`.
- Release notes: "A menu item's key now reaches its item before a `Ui.shortcut` on the same chord. A `press` step with an unknown modifier fails when the spec is read."

## Examples

Music (`examples/starter`) is the home, and its behaviour does not change. Its arrow keys seek and belong in no menu, so they stay `Ui.shortcut`s (`examples/starter/src/Player.roc:248-250`). The comment above them gains two sentences: why these keys are shortcuts, and that a key a person would look for in a menu goes on a menu item. That edit regenerates `cli/Bundle.roc`.

The contrived case, a menu item and a `Ui.shortcut` on one chord, is a spec that "Declare an app's commands and menus with Ui.menu_bar" adds to the fixture app `tests/apps/menus`. This issue adds nothing to it, since no spec can reach a menu item yet.

## References

- Local event monitors run before dispatch, and returning `nil` stops it: https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)
- `NSMenu.performKeyEquivalent(with:)`: https://developer.apple.com/documentation/appkit/nsmenu/performkeyequivalent(with:)
- The path of key events: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/EventArchitecture/EventArchitecture.html
- roc-signals `design.md`, "Keyboard input", which `host/Keys.swift:1-3` follows.
