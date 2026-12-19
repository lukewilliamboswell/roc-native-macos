---
title: Ask a question in a native alert with Ui.alert
area: windows
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Host.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/starter, cli/Bundle.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/architecture.adoc, models/window_ownership.qnt, tests/star/window, examples/starter/tests/star]
---

An app can ask "Delete 3 files?" in a standard macOS alert, attached to its window as a sheet, and hear which button the user chose. Today an app has no alert or dialog of any kind. The host's only `NSAlert` is the one it shows before it exits on an error (`host/Runtime.swift:119-127`), and the starter confirms a destructive action with a `confirm_button` widget it builds from ordinary buttons (`examples/starter/src/Panels.roc:38`, `docs/apps.adoc:484`).

## Proposed API

```roc
## How serious an alert is (NSAlert.Style).
AlertStyle : [Informational, Warning, Critical]

## One button of an alert. The first button answers Return. A `Cancel`
## button answers Escape and a `Destructive` one is drawn as destructive.
AlertButton(ctx) := {
	title : Str,
	on_press : HandlerOf(ctx, {}),
	role : [Normal, Cancel, Destructive] ?? Normal,
}

## An alert: when it shows, its detail text, how serious it is, and one to
## three buttons, the first being the default and at most one a `Cancel`.
AlertProps(ctx) := {
	presentation : Signal(ctx, [Presented, Dismissed]),
	buttons : List(AlertButton(ctx)),
	detail : Signal(ctx, Str) ?? Engine.const(""),
	style : AlertStyle ?? Informational,
}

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

The app owns whether the alert shows. A button's handler runs its writes and sets the state `presentation` reads, in one turn, as a dialog's close does on Windows. roc-native-windows has no alert: an app there builds a confirmation from `Ui.dialog`. macOS has a system alert with its own layout, icon and key equivalents, so this platform exposes it and keeps the sheet (see "Present a sheet on a window with Ui.sheet") for forms.

`presentation` is a two-tag signal where Windows's `Ui.dialog` takes `open : Signal(ctx, Bool)`, following the style guide's rule for closed sets. An empty `buttons` list, more than three buttons, or two `Cancel` buttons crashes when the element is built, naming `Ui.alert`. Escape can answer only one button.

## Host work

`Ui.alert` builds an `Engine.when` over `presentation` whose shown branch is a `ui-alert` element. Its attributes are `style` (`informational`, `warning`, `critical`) and `detail`; its text is the message. Each button is a `ui-alert-button` child with a `role` attribute (`normal`, `cancel`, `destructive`), its title as text and a `click` listener. Neither element has a view, and `ui-alert` takes no place in its parent's stack, as `ui-shortcut` takes none.

When a batch mounts a `ui-alert`, the host builds an `NSAlert` after that batch's `sync`: `messageText`, `informativeText`, `alertStyle`, and `addButton(withTitle:)` for each button in order. AppKit gives the first button Return. The host sets a `cancel` button's key equivalent to Escape, whatever its title, and sets `hasDestructiveAction` on a `destructive` one, as it does for `Ui.button` (`host/Views.swift:740-750`). It then calls `beginSheetModal(for:completionHandler:)` on the window whose tree holds the element. The completion handler runs on the main thread and dispatches `click` at the chosen button's node, which is one engine turn through `Host.send`.

The app's handler is expected to set `presentation` to `Dismissed`, which removes the element. If the element is removed while the alert is still up (other state changed it), the host ends the sheet with `endSheet(_:)` and delivers nothing. If a handler leaves `presentation` at `Presented`, the element is still mounted after AppKit has dismissed the alert, and the host shows it again, so the view always matches the state.

AppKit queues a second sheet on a window until the first is dismissed, and presents a `critical` alert over a sheet that is already up. The host relies on that and keeps no queue of its own.

`message` and `detail` are read when the alert is shown. `NSAlert` has no live update, so a change to either while it is up applies to the next presentation.

`NSAlert` is already in `host/interfaces.json`. `NSButton.hasDestructiveAction` and the key equivalent are messages to objects the catalog covers.

This needs no change to the host's structure for one window. With several windows it needs the window that owns a node, which "Open several windows over one store with Ui.windows" provides.

## Modelling

Quint. `models/window_ownership.qnt` models which windows, sheets and alerts exist and who owns them; the first issue of this area to land creates it, and this issue adds the alert. Its state is, for each mounted alert, its owner window and its phase (mounted and waiting, on screen, answered by AppKit with the click not yet dispatched), and a count of the answers delivered for each presentation. Its actions are `mountAlert`, `presentAlert` (after the batch's `sync`), `chooseButton` (the completion handler), `dispatchAnswer` (the engine turn), `unmountAlert` and `presentAgain` (the handler left `presentation` at `Presented`). It checks:

- `invOneAnswerPerPresentation`: a presentation delivers at most one `click`;
- `invNoAnswerAfterUnmount`: no `click` is dispatched at a button whose alert has been removed, which can happen when a timer dismisses the alert in the turn before the user's click is delivered;
- `invOneSheetShownPerWindow`: a window shows one alert at a time and the rest wait in order;
- `invNoOrphanedAlert`: an alert on screen has a live owner window;
- `invShownMatchesTreeAtRest`: when no turn is pending, an alert is on screen or waiting exactly when its element is mounted.

The witness runs are `answerThenDismissTest`, `dismissedByStateWhileUpTest`, `handlerLeavesPresentedTest`, `twoAlertsQueueTest` and `answerRacesUnmountTest`. Its host test is `host/tests/WindowOwnershipModelTests.swift`: it replays traces the model generates against the host's alert bookkeeping with a stand-in for `NSAlert`, restates the witness runs as cases of the same name and runs a seeded walk, which needs that bookkeeping to be separable from the panel. Replay only: every transition is on the main thread, the alert's completion handler included. `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameters.

roc-star. `tests/star/window/correctness.roc` gains the alert's cases; the first issue of this area to land creates the `window` family. The rule for `buttons` is a pure function the builder calls, and the suite checks over generated lists that it accepts exactly the lists of one to three buttons with at most one `Cancel`, and that the `style` and `role` words decode back to their tags. The suite of Music (`examples/starter`), `examples/starter/tests/star/correctness.roc`, generates a queue and a sequence of Ask, Confirm and Cancel, and checks that the queue changes only on a Confirm that follows an Ask. `tests/star/window/perf.roc` gains one workload, the alert built with a message of 64 to 65,536 bytes, `max_growth: Linear`; the button count is bounded at three, so it has no size to grow with.

## Tests

A spec run never shows a panel (`host/Spec.swift:6-10`), so the host does not present the `NSAlert` there. The alert's nodes are in the tree, and steps act on them:

- a new locator `(alert "Delete 3 files?")` finds a mounted alert by its message, and `(within (alert "…") (button "Delete"))` finds one of its buttons;
- `(click …)` on an alert's button dispatches its `click`, as the completion handler does;
- while an alert is mounted, a `click`, `fill`, `toggle`, `choose`, `select` or `press` aimed outside it fails the step, saying an alert is up, because the real window takes no events under a sheet;
- a dump shows the alert as `(alert "Delete 3 files?" :style warning (button "Delete" :role destructive) (button "Cancel" :role cancel))` under the window.

Music (`examples/starter`) has specs that confirm one alert and cancel another.

## Documentation

- `docs/ui.adoc`, a new "Alerts" section after "The window" (reference): the builder; that the first button answers Return and a `Cancel` button answers Escape; the limit of one to three buttons and one `Cancel`; that the message and detail are read when the alert shows; that the app dismisses it by changing `presentation`, and an alert left `Presented` shows again.
- `docs/windows.adoc` (how-to): a new section, "Ask before a destructive action", that walks through Music's Clear Queue: the cell that holds the question, the alert and its two handlers. It links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-alert` and `ui-alert-button`. `docs/architecture.adoc`, "Effects and threads" (explanation): the completion handler is one turn on the main thread.
- `docs/specs.adoc`, "Locators", "Steps" and "Dumps" (reference): the locator, the rule about steps under an alert, and the dumped form.
- Release notes: "`Ui.alert` asks a question in a native alert attached to the window."

## Examples

Music (`examples/starter`) takes this. Clear Queue and a preset's Delete ask in alerts ("Clear the queue?", "Delete “Aurora”?" with "You can't undo this.") in place of the `confirm_button` widget, which is removed; `section` and `labelled_slider` remain as the starter's widgets with local state.

A reader of the new code learns where a question lives: one cell in the store says what is being asked, the alert follows it, and each button's handler does its work and clears the cell in one turn. The comments say what to change to ask a different question from the same cell.

Every change to the starter regenerates `cli/Bundle.roc`. This change, the close guard and the full-screen layout can be adopted together so it is regenerated once. The starter's `README.md` links to "Ask before a destructive action".

## Open questions

- A suppression checkbox ("Don't ask again", `NSAlert.showsSuppressionButton`) is left out. I recommend adding it later as a `suppression` prop whose state the app keeps, once an app asks for it.
- `Engine.dialog_element` exists in the engine (`platform/Engine.roc:1005-1008`), but its open state crosses as an HTML property row that this host maps to `value` (`host/Host.swift:453-460`). I recommend `Engine.when`, which needs no new property and disposes the alert's state when it closes.

## References

- roc-native-windows: `platform/Ui.roc:884-917` (`Ui.dialog`), `docs/ui.adoc` ("Windows and dialogs").
- https://developer.apple.com/documentation/appkit/nsalert
- https://developer.apple.com/documentation/appkit/nsalert/beginsheetmodal(for:completionhandler:)
- https://developer.apple.com/documentation/appkit/nsalert/addbutton(withtitle:)
- https://developer.apple.com/documentation/appkit/nsalert/style
- https://developer.apple.com/documentation/appkit/nsbutton/hasdestructiveaction
- https://developer.apple.com/documentation/appkit/nswindow/endsheet(_:returncode:)
