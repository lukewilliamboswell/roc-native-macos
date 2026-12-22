---
title: Let an app's windows merge into tabs
area: windows
kind: feature
size: S
depends_on: ["Open several windows over one store with Ui.windows", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/elements/WindowKind.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, host/tests/WindowTabsTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift, tests/star/window/, tests/apps/windows/, examples/contacts/]
---

Windows sharing one kind can merge into one tabbed frame like Finder or Terminal, and the tab bar's plus button can ask the app to open a new tab. Today windows leave `tabbingMode` and `tabbingIdentifier` unset, so AppKit treats all host windows as one default group because they share the same `NSWindow` and delegate classes.

## Proposed API

```roc
## How windows in the same tab group merge. `FollowSystem` respects the
## user's System Settings preference; `Always` merges regardless.
TabMerge : [FollowSystem, Always]

## Whether a window can share a frame with others as a tab.
WindowTabs : [NoTabs, Tabs({ group : Str, merge : TabMerge })]

## Handler for the tab bar's `+` button.
WindowNewTab(ctx) : [NoNewTab, Handle(HandlerOf(ctx, {}))]

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	tabs : WindowTabs ?? NoTabs,
	on_new_tab : WindowNewTab(ctx) ?? NoNewTab,
}

## Pure word codecs shared with `Ui.window` and `tests/star/window/`.
encode_window_tabs : WindowTabs -> Try(Str, [EmptyTabGroup, InvalidTabGroupCharacter])
decode_window_tabs : Str -> Try(WindowTabs, [MalformedWindowTabs(Str)])
```

```roc
Ui.window(
	{
		tabs: Tabs({ group: "card", merge: FollowSystem }),
		on_new_tab: Handle(Engine.does([cells.open.update(|open| open.append(Document.untitled()))])),
		close: Handle(closed),
	},
	editor(row),
)
```

`NoTabs` is the default. An explicit `group` keeps distinct window kinds (such as document windows vs inspectors) from merging unintentionally. `TabMerge` maps `FollowSystem` -> `.automatic`, `Always` -> `.preferred`, and `NoTabs` -> `.disallowed`.

## Host work

`Ui.window` encodes `tabs` via `encode_window_tabs` (crashing with `"Ui.window: ..."` on empty `group` or `\0`/`\n`) as `"none"`, `"follow-system:<group>"`, or `"always:<group>"` (splitting on the first `:` cleanly preserves groups containing `:` or reserved words), and installs a `new-tab` listener when `on_new_tab` is `Handle(...)`.

On `@MainActor` in `WindowHost` / `WindowKind`:

- Tabbing mode and identifier: before showing the window (and on attribute updates), `NoTabs` sets `tabbingMode = .disallowed` and a unique per-window `tabbingIdentifier = "roc.notabs.\(windowID)"`; `Tabs({ group, merge })` sets `tabbingMode` (`.automatic` or `.preferred`) and `tabbingIdentifier = "roc.group.\(group)"`.
- Plus button (`newWindowForTab(_:)`): AppKit displays the tab bar's `+` button iff `newWindowForTab(_:)` exists in the responder chain starting at the window. Rather than mutating `responds(to:)` dynamically on `HostWindow`, attach a `NewTabWindowController: NSWindowController` (implementing `@objc func newWindowForTab(_ sender: Any?)` and holding `weak var windowHost: WindowHost?`) as `window.windowController` iff the `ui-window` node has a `new-tab` listener. Because `NSWindow.windowController` is `unowned(unsafe)` in AppKit, `WindowHost` stores `var newTabController: NewTabWindowController?` strongly so the controller stays alive while attached. On `NoNewTab` or `WindowHost` unmount/retire, explicitly break both links in order before releasing: `window.windowController = nil; newTabController?.window = nil; newTabController = nil` (`host/tests/WindowTabsTests.swift` verifies `+` visibility, responder chain behavior, and clean attach/detach/unmount lifetime on a real `NSWindow`).
- One-turn tab attachment: clicking `+` records `tabAsker = (windowID, generation, group)` on `Host` and dispatches `new-tab` through `Host.send` (respecting `TurnQueue` and `(windowID, generation)` validity). When a `ui-window` with the matching `group` mounts in that turn and the asker is still live (`invAskerIsLive`), the host calls `askerWindow.addTabbedWindow(newWindow, ordered: .above)` before ordering front. At `turnSettles`, `Host` clears `tabAsker = nil` unconditionally (`invTabRequestEndsWithTurn`).
- Activation and close: switching tabs makes the selected window main (`on_activate`), and closing a tab runs `close-request`.

`host/interfaces.json` catalogs `_OBJC_CLASS_$_NSWindowController` (plus `_OBJC_METACLASS_$_NSWindowController` if emitted by `nm -u`) under `AppKit` with Apple documentation evidence (`https://developer.apple.com/documentation/appkit/nswindowcontroller`).

## Modelling

Quint: extends `models/window_ownership.qnt` (`module window_ownership_rules` + `module window_ownership`, replay only on `@MainActor`).

- State added: each window's `tabGroup`, active `tabAsker`, and shared frame membership.
- Actions added (`step = any { nondet ... }` for `--mbt`): `newWindowForTab`, `dispatchNewTab`, `mountWindow` (joining `tabAsker`'s frame when groups match and asker is live), and `turnSettles` (clearing `tabAsker`).
- Invariants added (`allInvariants`): `invTabRequestEndsWithTurn`, `invTabsShareGroup`, `invNoTabsWithoutGroup`, `invAskerIsLive`.
- Witnesses added: `plusButtonAddsTabBesideAskerTest`, `handlerOpensNothingTest`, `handlerOpensOtherGroupTest`, `askerClosedInSameTurnTest`.
- Host test: `host/tests/WindowOwnershipModelTests.swift` replays generated traces and all four witnesses against the tab-grouping table.

roc-star: `tests/star/window/correctness.roc` verifies `decode_window_tabs(encode_window_tabs(t)?) == Ok(t)` for arbitrary non-empty `group` strings (including `":"`, `"none"`, `"follow-system"`, `"always"`) and verifies `""` or strings with `\0`/`\n` return `Err(...)`. `tests/star/window/perf.roc` checks `encode_window_tabs` and `decode_window_tabs` over 64 to 65,536 byte group names with `max_growth: Linear`. `examples/contacts/tests/star/correctness.roc` adds a `NewTab` event to Contacts' open-cards machine, verifying a new tab adds one open card and makes it front.

## Tests

- `Host.dumpWindow()` (`host/driver/Dump.swift`) prints `:tabs "card"` on a tabbed window.
- `(new-tab LOC)` (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`, `host/driver/Spec.swift`) triggers `newWindowForTab` on the targeted window, failing cleanly when `on_new_tab` is `NoNewTab`.
- Contacts (`examples/contacts`) spec asks for `(new-tab ...)` on a card window and expects a second card window in group `"card"`.
- `tests/apps/windows` covers `FollowSystem`, `Always`, `NoTabs`, and missing `on_new_tab` failure.
- `host/tests/WindowTabsTests.swift` verifies `NewTabWindowController` attachment/detachment controls `responds(to: #selector(NSWindow.newWindowForTab(_:)))` cleanly.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented happy and negative `expect`s for `encode_window_tabs` / `decode_window_tabs`.

## Documentation

- `docs/ui.adoc`, "Several windows" (reference): `WindowTabs`, `TabMerge`, `WindowNewTab`, `tabs`, `on_new_tab`, explicit `group` rule, `FollowSystem` vs `Always`, and `+` button visibility. Add `WindowTabs`, `TabMerge`, `WindowNewTab` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): "Open a window for each item" adds tabbing and `on_new_tab`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire": `tabs` attribute and `new-tab` event.
- `docs/specs.adoc`, "Steps" and "Dumps": `(new-tab LOC)` and `:tabs`.
- Release notes: "Windows that name a tab group can merge into tabs, and the tab bar's plus button asks the app for a new one."

## Examples

Contacts (`examples/contacts`, after "Open several windows over one store with Ui.windows") sets `tabs: Tabs({ group: "card", merge: FollowSystem })` and `on_new_tab` on its card windows while keeping the main address-book window `NoTabs`, with comments explaining why groups isolate card windows from the main window.

## Decisions

`newWindowForTab(_:)` is exposed via a dedicated `NewTabWindowController` (`window.windowController`) attached iff `on_new_tab` is `Handle(...)`, avoiding dynamic `responds(to:)` overrides on `HostWindow` while dynamically showing or hiding the tab bar's `+` button. Because `NSWindow.windowController` is `unowned(unsafe)`, `WindowHost` retains `var newTabController: NewTabWindowController?` strongly (while the controller holds `weak var windowHost: WindowHost?`) and breaks both links in order (`window.windowController = nil; newTabController?.window = nil; newTabController = nil`) on `NoNewTab` or unmount/retire to prevent dangling-pointer crashes.

## Performance

- **What can grow:** Windows in a tab group and groups. Opening or switching a tab must not depend on how many tabs are already open.
- **Record:** Contacts' `new-tab` spec, and a scenario in `bench/app` that opens a tab with 1, 8 and 32 tabs open and switches between them.
- **Expected cost:** A press of the plus button is 1 turn, plus the mount of one window. A switch is at most the activate turn. Views created equal the new window's own, and the other windows get no command, attribute or layout pass. Nothing while idle.
- **Look for:** The tab mode and identifier written on every update of every window, the other tabs laid out again when one is added, and an asker kept after the turn settles.
- **Queries:** `turns`, `syncs` (read by window: `view-create`, `attr-apply`, `layout-pass`, `window-resize`) and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `TabMerge`, `WindowTabs`, `WindowNewTab`, `WindowProps.{tabs,on_new_tab}`, `encode_window_tabs`, and `decode_window_tabs` with `##`-documented happy and negative `expect`s.
- [ ] `WindowHost`/`WindowKind` sets `.disallowed`/`.automatic`/`.preferred` with isolated `NoTabs` identifiers, stores `var newTabController: NewTabWindowController?` strongly on `WindowHost` (with `weak var windowHost: WindowHost?` inside `NewTabWindowController`) iff `on_new_tab` is set, breaks both links in order (`window.windowController = nil; newTabController?.window = nil; newTabController = nil`) on `NoNewTab` and unmount/retire, merges matching-group windows mounted during the same turn via `addTabbedWindow(_:ordered:)`, and clears `tabAsker` at `turnSettles`.
- [ ] `host/interfaces.json` catalogs `_OBJC_CLASS_$_NSWindowController` (plus `_OBJC_METACLASS_$_NSWindowController` if emitted by `nm -u`) under `AppKit` with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/window_ownership.qnt` passes `quint test` and `quint run --mbt` (all tab invariants and 4 witnesses); `host/tests/WindowOwnershipModelTests.swift` and `host/tests/WindowTabsTests.swift` pass under plain, ASan, and TSan builds.
- [ ] `tests/star/window/{correctness,perf}.roc` (`Linear`), `examples/contacts/tests/star/correctness.roc`, `(new-tab ...)`, `:tabs` dumps, Contacts specs, and `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `NSWindow`: `tabbingMode`, `tabbingIdentifier`, `allowsAutomaticWindowTabbing`, `addTabbedWindow(_:ordered:)`: https://developer.apple.com/documentation/appkit/nswindow
- `NSResponder.newWindowForTab(_:)`: https://developer.apple.com/documentation/appkit/nsresponder/newwindowfortab(_:)
- `NSWindowController`: https://developer.apple.com/documentation/appkit/nswindowcontroller
