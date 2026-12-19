---
title: Ask a question in a native alert with Ui.alert
area: windows
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/app/Host.swift, host/window/WindowHost.swift, host/core/TurnQueue.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/starter, cli/Bundle.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, docs/conventions.adoc, docs/search-config.tsv, models/window_ownership.qnt (new), host/tests/WindowOwnershipModelTests.swift (new), tests/star/window/ (new), examples/starter/tests/star/]
---

An app can ask "Delete 3 files?" in a standard macOS alert attached to its window as a sheet, and hear which button the user chose. Today an app has no alert or dialog. The host's only `NSAlert` is the fatal crash sheet in `host/abi/Runtime.swift` (`fatal`), and the starter confirms a destructive action with a `confirm_button` widget built from ordinary buttons (`examples/starter/src/Panels.roc`).

## Proposed API

```roc
## How serious an alert is (`NSAlert.Style`).
AlertStyle : [Informational, Warning, Critical]

## Role of an alert button. `Normal` is plain; `Cancel` answers Escape;
## `Destructive` draws with destructive emphasis.
AlertButtonRole : [Normal, Cancel, Destructive]

## Whether an alert is shown on its owner window.
AlertPresentation : [Presented, Dismissed]

## One button of an alert. The first button answers Return.
AlertButton(ctx) := {
	title : Str,
	on_press : HandlerOf(ctx, {}),
	role : AlertButtonRole ?? Normal,
}

## An alert: when it shows, its detail text, how serious it is, and one to
## three buttons, the first being the default and at most one `Cancel`.
AlertProps(ctx) := {
	presentation : Signal(ctx, AlertPresentation),
	buttons : List(AlertButton(ctx)),
	detail : Signal(ctx, Str) ?? Engine.const(""),
	style : AlertStyle ?? Informational,
}

## Validate an alert's button list: 1 to 3 buttons and at most one `Cancel`.
validate_alert_buttons : List(AlertButton(ctx)) -> Try(List(AlertButton(ctx)), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])

## An alert titled `message`, shown as a sheet on the window that holds
## it while `presentation` is `Presented`. It takes no room in the layout.
alert : Signal(ctx, Str), AlertProps(ctx) -> Elem(ctx)
```

```roc
Ui.alert(
	"Delete 3 files?",
	{
		presentation: cells.asking.signal(),
		detail: Engine.const("You can't undo this."),
		style: Warning,
		buttons: [
			{ title: "Delete", role: Destructive, on_press: Engine.does([delete_selected, cells.asking.set(Dismissed)]) },
			{ title: "Cancel", role: Cancel, on_press: Engine.does([cells.asking.set(Dismissed)]) },
		],
	},
)
```

The app owns whether the alert shows. A button's handler runs its writes and sets the state `presentation` reads in one turn, as a dialog's close does on Windows. `roc-native-windows` has no alert; an app there builds a confirmation from `Ui.dialog`. macOS has a system alert with its own layout, icon, and key equivalents, so this platform exposes it and keeps `Ui.sheet` for forms.

`presentation` uses the closed two-tag union `AlertPresentation` (`[Presented, Dismissed]`) rather than `Bool`. `Ui.alert` validates `buttons` via the pure function `validate_alert_buttons`; an empty list, more than three buttons, or two `Cancel` buttons hits `crash "Ui.alert: ..."` when the element is built.

## Host work

`Ui.alert` builds an `Engine.when` over `presentation` whose shown branch is a `ui-alert` element (`Engine.element`). Its attributes are `style` (`informational`, `warning`, `critical`) and `detail`; its text is the message. Each button is a `ui-alert-button` child with a `role` attribute (`normal`, `cancel`, `destructive`), its title as text, and a `click` listener. Neither element has a view, and `ui-alert` takes no room in its parent's stack, like `ui-shortcut`. A `ui-alert-button` outside `ui-alert`, or a `ui-alert` with 0 or more than 3 button children or 2 `cancel` children, is a `fatal` error naming the element.

When a batch mounts a `ui-alert`, the host records a unique monotonic `presentationID: UInt64` on the node and, after that batch's `sync`, builds an `NSAlert`: `messageText`, `informativeText`, `alertStyle`, and `addButton(withTitle:)` for each button in order. AppKit assigns Return to the first button. The host sets a `cancel` button's key equivalent to Escape (`\u{1b}`), whatever its title, and sets `hasDestructiveAction = true` on a `destructive` button (`setRole` in `host/window/Views.swift`). It then calls `beginSheetModal(for:completionHandler:)` on the `WindowHost`'s `NSWindow` resolved via `Host.window(of:)`.

`TurnQueue` and re-entrancy rules:

- `beginSheetModal(for:completionHandler:)` attaches a sheet asynchronously without running an app-blocking modal loop, so `TurnQueue` continues running timer, HTTP, and worker turns on `@MainActor` while the alert is up.
- Each `NSAlert` completion handler runs on `@MainActor` capturing `[weak host, weak windowHost, presentationID]`. It checks `!host.halted && !host.engine.dropped`, confirms `presentationID` is still active and `alertNode` is still mounted, marks `presentationID` answered, and dispatches `click` at the chosen button's node through `Host.send` (which queues in `TurnQueue` if `applying` is true).
- If the `ui-alert` node is removed while still on screen (for example by a timer turn or another state change), the host marks `presentationID` retired before calling `ownerWindow.endSheet(alert.window)`, so any synchronous completion callback from `endSheet` sees the retired ID and delivers nothing.
- On `Host.retire()` (`reload()`) or `Host.stop()`, every active or queued alert marks its `presentationID` retired and calls `endSheet` before abandoning the engine.
- If the handler leaves `presentation` at `Presented`, the element stays mounted after AppKit dismissed the alert, so after the turn settles the host presents a fresh `NSAlert` (`presentAgain`) to match the tree.

AppKit queues a second sheet on a window until the first is dismissed, and presents a `critical` alert over a sheet that is already up. The host relies on AppKit's sheet queue and keeps no separate presentation queue of its own, though bookkeeping tracks each mounted `ui-alert` by `presentationID`.

`message` and `detail` are read when the alert is shown. `NSAlert` has no live update, so changes while shown apply only to the next presentation; empty strings (`""`) are valid for both.

`NSAlert` is already in `host/interfaces.json`. `NSButton.hasDestructiveAction` and `keyEquivalent` are messages to classes already in the catalog.

## Modelling

Quint: `models/window_ownership.qnt` (`module window_ownership_rules` with `const` bounds and `module window_ownership`, replay only on `@MainActor`) models which windows, sheets, and alerts exist and who owns them. This issue creates the model.

- State: for each mounted alert (up to `const MAX_ALERTS = 3`), its owner window, `presentationID`, phase (`Waiting`, `OnScreen`, `Answered`), and delivered click count per presentation.
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `mountAlert`, `presentAlert` (after batch `sync`), `chooseButton` (completion handler), `dispatchAnswer` (engine turn), `unmountAlert`, `retire`, and `presentAgain`.
- Invariants (`allInvariants`):
  - `invOneAnswerPerPresentation`: a presentation delivers at most one `click`.
  - `invNoAnswerAfterUnmount`: no `click` is dispatched at a button whose alert was removed or retired while waiting or on screen.
  - `invOneSheetShownPerWindow`: a window shows one alert at a time and others wait in order.
  - `invNoOrphanedAlert`: an alert on screen has a live owner window.
  - `invShownMatchesTreeAtRest`: when no turn is pending, an alert is on screen or waiting iff its element is mounted.
- Witnesses: `answerThenDismissTest`, `dismissedByStateWhileUpTest`, `handlerLeavesPresentedTest`, `twoAlertsQueueTest`, `answerRacesUnmountTest`.
- Host test: `host/tests/WindowOwnershipModelTests.swift` replays generated traces against the host's alert bookkeeping with a stand-in for `NSAlert`, restates all five witness runs as cases of the same name, and runs a seeded random walk.

roc-star: `tests/star/window/correctness.roc` creates the `window` family, and `platform/UiWords.roc` holds the pure word codecs and validators.

- Over generated lists of buttons (including lengths `0..6` and multiple `Cancel` buttons), `validate_alert_buttons` accepts iff length is `1..3` and `Cancel` count is `<= 1`; `AlertStyle` and `AlertButtonRole` words round-trip to their exact tags and arbitrary unknown strings fail with a named tag.
- `examples/starter/tests/star/correctness.roc` generates a queue and a sequence of Ask, Confirm, and Cancel, checking that the queue changes only on Confirm following Ask.
- `tests/star/window/perf.roc` adds a workload encoding `ui-alert` messages of 64 to 65,536 bytes with `max_growth: Linear`.

## Tests

A driven run (`Settings.current.alerts == false`, `host/core/Settings.swift`) never presents a real `NSAlert` (`host/driver/Spec.swift`). The alert's nodes stay in the tree, and spec steps act on them:

- `(alert "Delete 3 files?")` finds a mounted alert by its message, and `(within (alert "…") (button "Delete"))` finds one of its buttons.
- `(click …)` on an alert's button dispatches `click`, matching the completion handler.
- While an alert is mounted, a `click`, `fill`, `toggle`, `choose`, `select`, or `press` aimed outside it fails the step, saying an alert is up, because the real window rejects events under a sheet.
- A dump prints `(alert "Delete 3 files?" :style warning (button "Delete" :role destructive) (button "Cancel" :role cancel))` under the window (`host/driver/Dump.swift`).

Music (`examples/starter`) adds specs that confirm one alert and cancel another. `platform/Ui.roc` and `platform/UiWords.roc` add `##`-documented `expect`s for `validate_alert_buttons` (happy and all 3 negative cases) and attribute word round-trips.

## Documentation

- `docs/ui.adoc`, new "Alerts" section after "The window" (reference): `Ui.alert`, `AlertProps`, `AlertButton`, Return/Escape defaults, the 1–3 buttons and single-`Cancel` rule, that message/detail are read at presentation, and re-presentation when left `Presented`. Add `alert` row to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Ask before a destructive action", walking through Music's Clear Queue cell, alert, and button handlers.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-alert` and `ui-alert-button`. `docs/architecture.adoc`, "Effects and threads" (explanation): the completion handler as one turn on `@MainActor` via `TurnQueue`.
- `docs/specs.adoc`, "Locators", "Steps", and "Dumps" (reference): `(alert ...)`, the blocking rule while an alert is up, and the dumped form.
- `docs/conventions.adoc`, "The models" (reference): add `models/window_ownership.qnt` (replay only).
- Release notes: "`Ui.alert` asks a question in a native alert attached to the window."

## Examples

Music (`examples/starter`) takes this: Clear Queue and preset Delete ask in alerts ("Clear the queue?", "Delete “Aurora”?" with "You can't undo this.") in place of `confirm_button`, which is removed; `section` and `labelled_slider` stay as local widgets. Comments explain where the question cell lives and how button handlers clear it in one turn. `cli/Bundle.roc` regenerates via `blueprint run check -- tool --update`, and `examples/starter/README.md` links to "Ask before a destructive action".

## Decisions

Suppression checkboxes (`showsSuppressionButton`, "Don't ask again") stay out of `AlertProps` until an app requires them; adding a defaulted field later will not break callers. Alerts mount via `Engine.when` rather than `Engine.dialog_element`, because `Engine.when` disposes alert state cleanly when dismissed and avoids mapping HTML dialog properties.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` expose `AlertStyle`, `AlertButtonRole`, `AlertPresentation`, `AlertButton`, `AlertProps`, `alert`, and pure `validate_alert_buttons`, with `crash "Ui.alert: ..."` on invalid buttons and `##`-documented happy and negative `expect`s.
- [ ] Host builds `NSAlert` (`beginSheetModal`), assigns Return to button 0, Escape to `Cancel`, and `hasDestructiveAction` to `Destructive`, retires `presentationID` before `endSheet` on unmount/`retire()`/`stop()`, and routes completion handlers through `@MainActor` `TurnQueue` without delivering stale or duplicate clicks.
- [ ] `models/window_ownership.qnt` passes `quint test` and `quint run --mbt` (all invariants and 5 witnesses); `host/tests/WindowOwnershipModelTests.swift` passes trace replay, witnesses, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/window/{correctness,perf}.roc` (`Linear` message encoding) and `examples/starter/tests/star/correctness.roc` pass; `(alert ...)` locator, step blocking, dumps, and Music specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/architecture.adoc`, `docs/specs.adoc`, `docs/conventions.adoc`, and `docs/search-config.tsv` are updated; `cli/Bundle.roc` is regenerated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `platform/Ui.roc` (`Ui.dialog`), `docs/ui.adoc` ("Windows and dialogs").
- `NSAlert`: https://developer.apple.com/documentation/appkit/nsalert
- `NSAlert.beginSheetModal(for:completionHandler:)`: https://developer.apple.com/documentation/appkit/nsalert/beginsheetmodal(for:completionhandler:)
- `NSAlert.addButton(withTitle:)`: https://developer.apple.com/documentation/appkit/nsalert/addbutton(withtitle:)
- `NSAlert.Style`: https://developer.apple.com/documentation/appkit/nsalert/style
- `NSButton.hasDestructiveAction`: https://developer.apple.com/documentation/appkit/nsbutton/hasdestructiveaction
- `NSWindow.endSheet(_:returnCode:)`: https://developer.apple.com/documentation/appkit/nswindow/endsheet(_:returncode:)
