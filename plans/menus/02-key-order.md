---
title: Match a key against the focused element, the menu bar, then Ui.shortcut
area: menus
kind: refactor
size: M
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/window/Keys.swift, host/app/Host.swift, host/window/WindowHost.swift, host/driver/Script.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/key_dispatch.qnt (new), host/tests/KeyDispatchModelTests.swift (new), tests/star/spec/, examples/starter/, cli/Bundle.roc (regenerated), docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, models/README.md]
---

A menu item's key equivalent always reaches its item unless the focused control declared that key for itself, and a `Ui.shortcut` hears only the keys no menu item has. Today the host's local monitor (`Host.start` in `host/app/Host.swift`) offers every key event to the engine's keymaps before AppKit sees it. `deliverKey` (`host/window/Keys.swift`) tries the elements at and above the focused view, then the document handlers, and a heard `prevent` entry swallows the event. So `Ui.shortcut([Ui.command("q")], …)` takes Command-Q from Quit, and the same would happen to any menu item an app declares.

## Proposed API

No author-facing `Ui` API changes. In `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`), `press` and `expect-menu-bar` `:key` parse into a validated opaque `SpecChord`:

```roc
## Normalized modifier state inside a spec chord.
ModState : [Off, On]

## Validated keyboard chord for `press` and `expect-menu-bar` `:key`.
SpecChord :: {
	ctrl : ModState,
	opt : ModState,
	shift : ModState,
	cmd : ModState,
	key : Str,
}.{
	## Parse words such as `"cmd+shift+n"` or `"opt+cmd+h"`. Unknown modifiers
	## fail at spec parse time; `alt` normalizes to `opt`; duplicate modifiers
	## deduplicate; single ASCII letter keys lowercase for comparison.
	parse : Str -> Try(SpecChord, [EmptyChord, UnknownModifier(Str), MissingKeyName])

	## Canonical lowercase representation (`ctrl`, `opt`, `shift`, `cmd`, then key).
	to_str : SpecChord -> Str

	is_eq : _
	to_hash : _
}
```

## Host work

The local monitor (`NSEvent.addLocalMonitorForEvents`) first scopes `Host.key(_:)` to live, unblocked host surfaces: if `event.window` is `nil`, is not a registered host window, sheet, or popover (for example `NSAlert`, `NSOpenPanel`, `NSSavePanel`, `NSColorPanel`, or `NSPrintPanel`), or has an `attachedSheet != nil`, `Host.key(_:)` returns `event` untouched immediately so system panels and attached sheets handle their own keys without interference.

For a registered, unblocked host window, sheet, or popover, the monitor matches a `keyDown` on `@MainActor` in four steps and stops at the first that hears it:

1. Element keymaps (`hearInElements`): walk from the focused node up to the root; the nearest element whose `keymap-down` hears the key handles it. If `prevent` is true, return `true` (consuming the event); if `prevent` is false (kept default), stop matching further handlers and return `false` so AppKit receives the event.
2. The menu bar (`hearInMenu`): skipped for `keyUp`, skipped when `!flags.contains(.command) && !flags.contains(.control) && inText` so a menu item bound to Space or a plain key never intercepts typing, and skipped on sheet or popover windows for `Return`, `Escape`, and `⌘.` so `NSApp.mainMenu?.performKeyEquivalent(with: event)` never runs ahead of sheet/popover confirmation and cancellation handling. Otherwise call `NSApp.mainMenu?.performKeyEquivalent(with: event)`. If it returns `true`, consume the event (returning `nil` from the monitor). In a driven spec run (`Settings.current.screen == .virtual`), skip system standard items so `(press "cmd+q")` does not terminate the runner; app-declared items join when `Ui.menu_bar` lands.
3. Document handlers (`hearInDocument`): walk `documentKeys.reversed()` (most recently mounted first). "Stop plain-key shortcuts taking keys from the focused control" moves plain/non-Command chords here behind AppKit's responder chain (`HostWindow.keyDown`), while Command/Control chords keep step 3 here.
4. AppKit: return the event to AppKit so text entry, the key view loop, sheet/popover `Return`/`Escape`/`⌘.` handling, and the default button handle it.

`deliverKey` splits into `hearInElements`, `hearInMenu`, and `hearInDocument`, called in order by `Host.key(_:)` (`host/window/Keys.swift`). Each matched engine handler runs one synchronous turn via `Host.send` (entering `TurnQueue` if a turn is already applying). `Keymap` supports the Protocol 25/26 fifth modifier slot `P` (primary), mapping `P` to Command (`flags & 8`) alongside `M`.

`Host.press(_:)` (`host/driver/Script.swift`) uses the same ordered dispatch path.

When `LISTEN` mounts a document key handler (`kind == 4`, `policies & 16 != 0`) whose chord matches an enabled item in `NSApp.mainMenu`, the host prints a one-sentence warning once on `stderr` naming the chord and the shadowed menu item.

The local monitor in `Host.start` routes `event.window` through the registered host window, sheet, and popover table (returning `event` untouched for unregistered system panels and windows with `attachedSheet != nil`), ready for sheets, popovers, and multi-window support.

No catalog change: `NSMenu` is already in `host/interfaces.json`.

## Modelling

Quint: `models/key_dispatch.qnt` (`module key_dispatch_rules` with `const` bounds and `module key_dispatch`, replay only on `@MainActor`) models who hears a key.

- State: three nodes in a line from the focused view up to the root, each with or without a keymap (`prevent` or keep-default); `inText` flag; menu items (chord, enabled flag, system vs app flag); document handlers in mount order; `driven` flag; last handler run; and whether AppKit received the event. Four chords suffice (`Command-N`, `Command-Q`, `Space`, `Escape`).
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `key` (calling `hearInElements`, `hearInMenu`, `hearInDocument`), `press`, `setKeymap`, `listen`, `forget`, `focus`, and `setEnabled`.
- Invariants (`allInvariants`):
  - `invAtMostOneHandler`: a key runs at most one of an element handler, a menu item's action, or a document handler.
  - `invOneOutcome`: every key ends as prevented by a keymap, taken by a menu item, or passed to AppKit.
  - `invMenuItemOnce`: a menu item's action runs at most once per key (never both in `hearInMenu` and AppKit).
  - `invFocusedKeymapFirst`: when a keymap at or above the focused view hears a key, `hearInMenu` performs nothing.
  - `invMenuBeforeDocument`: a document handler never hears a chord held by an enabled menu item.
  - `invMenuNeverTakesTypedText`: `hearInMenu` performs nothing for a key without Command or Control while `inText` is true.
  - `invNothingAfterForget`: a forgotten node's handler never receives a key.
  - `invPressSkipsSystemItems`: `press` never invokes a system standard item.
  - `invForeignOrBlockedWindowUntouched`: keys delivered to an unregistered window (`NSAlert`, `NSOpenPanel`, `NSSavePanel`, `NSColorPanel`, `NSPrintPanel`) or a window with `attachedSheet != nil` pass through untouched, and `Return`/`Escape`/`⌘.` on a sheet or popover bypass `hearInMenu`.
- Witnesses: `shortcutShadowedByMenuItemTest`, `disabledItemLetsShortcutHearTest`, `focusedKeymapBeatsMenuItemTest`, `spaceInTextFieldIsTypedTest`, `keptDefaultReachesAppKitTest`, `pressSkipsQuitTest`, `systemPanelPassesThroughUntouchedTest`, `sheetCancelBypassesMenuBarTest`.
- Host test: `host/tests/KeyDispatchModelTests.swift` replays generated traces against `hearInElements`, `hearInMenu`, and `hearInDocument` (passing focused node, `inText`, and an `NSMenu` directly so no key window is needed), verifies that unregistered panels and windows with `attachedSheet != nil` return `event` untouched and that sheet/popover `Return`/`Escape`/`⌘.` skip `mainMenu?.performKeyEquivalent`, restates all eight witnesses, and runs a seeded walk.

roc-star: extends `tests/star/spec/` with `SpecChord`:

- `tests/star/spec/correctness.roc` adds a `chord words` target generating modifier words in any order, duplicates, `alt`/`opt`, ASCII letters in both cases, digits, punctuation, named keys, multi-byte UTF-8, and arbitrary invalid strings. `SpecChord.parse` never crashes; `SpecChord.parse(SpecChord.to_str(c)) == Ok(c)`; texts differing only in modifier order/repetition, `alt` vs `opt`, or ASCII letter case parse equal; distinct modifiers or keys parse unequal; unknown modifiers fail with `UnknownModifier` naming the word.
- `tests/star/spec/perf.roc` adds a workload parsing `n` `press` steps in `Linear` time over 64, 128, 256, 512, 1,024, and 2,048 steps.

## Tests

Existing example specs using `press` (`Command-N`, `Command-K`, `Command-L`, arrows) stay valid because no standard menu item uses those chords. Ordering between an app menu item and a `Ui.shortcut` on the same chord gets a spec in "Declare an app's commands and menus with Ui.menu_bar"; here `KeyDispatchModelTests.swift` verifies it plus a manual PR check (an app with `Ui.shortcut([Ui.command("q")], ...)` quits on Command-Q and prints the shadowing warning).

`cli/Spec.roc` adds `##`-documented happy and negative `expect`s for `SpecChord.parse` and `:key` chord comparison, copied byte-identically to `scripts/src/Spec.roc`.

## Documentation

- `docs/ui.adoc`, "Keys" (reference): key matching order, that a menu item's key belongs to the menu, that plain-key menu items yield while typing in text, and that `Ui.shortcut` is for keys not in a menu.
- `docs/architecture-views.adoc`, "Keys" (explanation): the local-monitor window-scoping guard (passing unregistered system panels and windows with `attachedSheet != nil` through untouched, and yielding sheet/popover `Return`/`Escape`/`⌘.` ahead of `mainMenu?.performKeyEquivalent`), the four steps, three functions, what `press` skips, the shadowing warning, and a Mermaid flowchart of the dispatch order.
- `docs/specs.adoc`, "Steps" (reference): `press` accepts modifiers in any order (`alt` = `opt`) and rejects unknown modifiers at parse time.
- `docs/conventions.adoc`, "The models" (reference) and `models/README.md`: add `key_dispatch` (replay only).
- Release notes: "A menu item's key now reaches its item before a `Ui.shortcut` on the same chord. A `press` step with an unknown modifier fails when the spec is read."

## Examples

Music (`examples/starter/src/Player.roc`) keeps its arrow-key seeking shortcuts and updates the comment above them to explain why keys without a menu item stay `Ui.shortcut`s while menu commands go on menu items. Regenerate `cli/Bundle.roc` via `blueprint run check -- tool --update`.

## Decisions

`Host.key(_:)` inside `NSEvent.addLocalMonitorForEvents` immediately returns `event` untouched when `event.window` is not a registered host window, sheet, or popover (`NSAlert`, `NSOpenPanel`, `NSSavePanel`, `NSColorPanel`, `NSPrintPanel`) or when `event.window` has an `attachedSheet != nil`, so AppKit's system dialogs and attached modal sheets never lose keys to host monitors. On sheet and popover windows, `Return`, `Escape`, and `⌘.` bypass `NSApp.mainMenu?.performKeyEquivalent(with:)` so modal confirmation and cancellation always take priority over menu bar items.

## Acceptance Criteria

- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) defines `SpecChord` (`parse`, `to_str`, `is_eq : _`, `to_hash : _`), rejecting unknown modifiers, empty chords, and missing keys at parse time with `##`-documented `expect`s, and compares `expect-menu-bar` `:key` values as `SpecChord`s.
- [ ] `host/window/Keys.swift` scopes `Host.key(_:)` inside `NSEvent.addLocalMonitorForEvents` to return `event` untouched for unregistered windows (`NSAlert`, `NSOpenPanel`, `NSSavePanel`, `NSColorPanel`, `NSPrintPanel`) and windows with `attachedSheet != nil`, avoids running `mainMenu?.performKeyEquivalent` ahead of sheet/popover `Return`/`Escape`/`⌘.` handling, splits `deliverKey` into `hearInElements`, `hearInMenu`, and `hearInDocument`, skips `hearInMenu` on `keyUp` or non-Command/Control keys in text entry, skips system standard items in driven `press`, routes by `WindowHost`, supports `P` primary chords, and logs one shadowing warning per shadowed document key handler mount.
- [ ] `models/key_dispatch.qnt` passes `quint test` and `quint run --mbt` (all 9 invariants and 8 witnesses); `host/tests/KeyDispatchModelTests.swift` passes trace replay, witnesses, system-panel/sheet guard checks, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/spec/{correctness,perf}.roc` (`chord words` + `Linear` over 64..2,048 `press` steps) pass; `cli/Bundle.roc` is regenerated; `docs/ui.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/conventions.adoc`, `models/README.md`, and `blueprint run check` pass.

## References

- `NSEvent.addLocalMonitorForEvents(matching:handler:)`: https://developer.apple.com/documentation/appkit/nsevent/addlocalmonitorforevents(matching:handler:)
- `NSMenu.performKeyEquivalent(with:)`: https://developer.apple.com/documentation/appkit/nsmenu/performkeyequivalent(with:)
- Event Architecture: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/EventArchitecture/EventArchitecture.html
- `roc-signals` `design.md`, "Keyboard input".
