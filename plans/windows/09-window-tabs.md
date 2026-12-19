---
title: Let an app's windows merge into tabs
area: windows
kind: feature
size: S
depends_on: ["Open several windows over one store with Ui.windows", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Host.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/window_ownership.qnt, tests/star/window, examples/contacts]
---

Windows of the same kind can share one frame as tabs, the way Finder and Terminal windows do, and the tab bar's plus button can ask the app for a new one. Today the host never sets `tabbingMode` or `tabbingIdentifier` (neither appears in `host/`), so every window it makes is left to AppKit's defaults. With one window there is nothing to merge. Once "Open several windows over one store with Ui.windows" lands, AppKit's default identifier would treat all of the host's windows as one group, because it is derived from the window and delegate classes, and those are the same for a document window and an inspector.

## Proposed API

```roc
## Whether a window can share a frame with others as a tab. Windows with
## the same `group` merge. `FollowSystem` tabs them when the user's
## setting says to; `Always` tabs them whatever the setting.
WindowTabs : [NoTabs, Tabs({ group : Str, merge : [FollowSystem, Always] })]

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	tabs : WindowTabs ?? NoTabs,
	on_new_tab : [NoNewTab, Handle(HandlerOf(ctx, {}))] ?? NoNewTab,
}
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

The default is `NoTabs`. The platform cannot tell which of an app's windows are alike, so an app names the group. roc-native-windows has no tabbed top-level windows, so there is no precedent to follow. The three cases are `NSWindow.TabbingMode`'s (`disallowed`, `automatic`, `preferred`) in plainer words.

## Host work

`Ui.window` sends a `tabs` attribute: `none`, or `follow-system:` or `always:` followed by the group. The host maps it to `tabbingMode` (`.disallowed`, `.automatic`, `.preferred`) and sets `tabbingIdentifier` to the group. It applies both before the window is first shown. `NoTabs` sets `.disallowed`, so an app that names no group never has its windows merged.

AppKit shows a plus button on a tab bar only when `newWindowForTab(_:)` exists in the responder chain that starts at the window. `HostWindow` (`host/App.swift:14-18`) implements it and dispatches `new-tab` at the window's node, one engine turn on the main thread. It reports that it responds to the selector only while the node has a `new-tab` listener, so a window without `on_new_tab` shows no plus button.

The app's handler adds a declaration to its list, and the host mounts the new `ui-window` in the same turn. The host remembers which window asked, and adds a window of the same group mounted in that turn to it with `addTabbedWindow(_:ordered:)`, so the new tab opens beside the one that asked.

Selecting a tab makes its window main, which `on_activate` already reports. Closing a tab is the window's close request.

No new symbols are expected in `host/interfaces.json`. The menu items for tabs (Show Tab Bar, Merge All Windows) belong to the menu bar work.

This needs nothing from the host's structure beyond what `Ui.windows` needs.

## Modelling

Quint. `models/window_ownership.qnt` gains the tab request. The new state is each window's tab group, the window that asked for a tab, and which windows share a frame. The new actions are `newWindowForTab`, `dispatchNewTab`, the `mountWindow` the model has (which now joins the asker's frame when the groups match) and `turnSettles`, which forgets the asker. It checks:

- `invTabRequestEndsWithTurn`: the asker is remembered for one turn only, so a window mounted by a later turn opens on its own;
- `invTabsShareGroup`: windows in one frame have the same group;
- `invNoTabsWithoutGroup`: a `NoTabs` window is never in a frame with another;
- `invAskerIsLive`: a window is never added to the frame of a window that the same turn removed.

The witness runs are `plusButtonAddsTabBesideAskerTest`, `handlerOpensNothingTest`, `handlerOpensOtherGroupTest` and `askerClosedInSameTurnTest`. `host/tests/WindowOwnershipModelTests.swift` gains the new actions and witness cases, and reads which windows the table asked AppKit to tab. Replay only: every transition is on the main thread.

roc-star. `tests/star/window/correctness.roc` gains the `tabs` word: it decodes back to the value for any generated group, including a group that holds a colon or is one of the words `none`, `follow-system` and `always`. The machine in the `logic/` package of Contacts (`examples/contacts`) gains a NewTab event, and `examples/contacts/tests/star/correctness.roc` gains the rule that a new tab adds exactly one open card and makes it the front one. `tests/star/window/perf.roc` gains the word over groups of 64 to 65,536 bytes with `max_growth: Linear`.

## Tests

A driven window is never key and shows no tab bar the host can inspect, so specs check what the host asked for and what the app did:

- a dump's window line gains `:tabs "card"` for a window that can tab;
- a new step `(new-tab LOC)` asks for a tab on the window LOC finds, as the plus button does, and fails on a window with no `on_new_tab`.

Contacts has a spec that asks for a tab on a card's window and expects a second card window with the same group.

`platform/Ui.roc` gets `expect`s for the three `tabs` words.

## Documentation

- `docs/ui.adoc`, "Several windows" (reference): `tabs` and its default; that an app names the group because the platform cannot tell which windows are alike; that `FollowSystem` obeys the user's setting in System Settings and `Always` does not; `on_new_tab` and that the plus button shows only with it.
- `docs/windows.adoc` (how-to): "Open a window for each item" gains a part on letting those windows tab.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): the `tabs` attribute and the `new-tab` event.
- `docs/specs.adoc`, "Steps" and "Dumps" (reference): `(new-tab LOC)` and `:tabs`.
- Release notes: "Windows that name a tab group can merge into tabs, and the tab bar's plus button asks the app for a new one."

## Examples

Contacts (`examples/contacts`) takes this after "Open several windows over one store with Ui.windows". Its card windows share the group "card", so a user who prefers tabs gets every open card in one window, and the tab bar's plus button opens a card for a new person beside the current one. The main window stays out of the group.

The new code is two fields on the card's `Ui.window`. Its comments say why the main window names no group, and that the plus button's handler adds a row like any other way of opening a card.

## Open questions

- Reporting to AppKit that `HostWindow` responds to `newWindowForTab(_:)` only when a listener exists is my reading of the documented rule ("only if this method exists" in the responder chain). I recommend confirming it on a real window before settling the design; the fallback is one more window class that always has the method.

## References

- https://developer.apple.com/documentation/appkit/nswindow/tabbingmode-swift.property
- https://developer.apple.com/documentation/appkit/nswindow/tabbingmode-swift.enum
- https://developer.apple.com/documentation/appkit/nswindow/tabbingidentifier-swift.property
- https://developer.apple.com/documentation/appkit/nswindow/allowsautomaticwindowtabbing
- https://developer.apple.com/documentation/appkit/nsresponder/newwindowfortab(_:)
- https://developer.apple.com/documentation/appkit/nswindow/addtabbedwindow(_:ordered:)
