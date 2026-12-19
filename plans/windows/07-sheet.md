---
title: Present a sheet on a window with Ui.sheet
area: windows
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Host.swift, host/Views.swift, host/App.swift, host/Keys.swift, host/Hover.swift, host/Files.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/window_ownership.qnt, tests/apps/windows]
---

An app can show a form or a set of options in a sheet, the panel that slides down over a window and holds it until the user finishes: "New Contact", "Export…", settings for one document. Today an app has one window and nothing modal. The only sheets the host presents are the open and save panels (`host/Files.swift:387`, `:428`), and the host owns exactly one node tree, shown in one window's content view (`host/Host.swift:22-27`, `:75-131`).

## Proposed API

```roc
## A sheet: when it shows, what Escape does, and a name for it.
SheetProps(ctx) := {
	presentation : Signal(ctx, [Presented, Dismissed]),
	on_cancel : HandlerOf(ctx, {}),
	label : Signal(ctx, Str) ?? Engine.const(""),
}

## A sheet holding `content`, attached to the window that holds this
## element while `presentation` is `Presented`. It takes no room in the
## layout. `content` is built when the sheet shows and disposed when it
## closes, with any state inside it.
sheet : SheetProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.sheet(
	{ presentation: cells.adding.signal(), on_cancel: Engine.does([cells.adding.set(Dismissed)]), label: Engine.const("New Contact") },
	Ui.form(
		{ on_submit: added },
		[
			Ui.text("New Contact", { style: Headline }),
			Ui.text_field(cells.draft_name.signal(), { on_input: Engine.handle(|typed| [cells.draft_name.set(typed)]) }),
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.spacer(),
					Ui.button("Cancel", { role: Cancel, on_press: Engine.does([cells.adding.set(Dismissed)]) }),
					Ui.submit_button("Add", {}),
				],
			),
		],
	),
)
```

This is the macOS form of `Ui.dialog` on Windows (roc-native-windows `platform/Ui.roc:884-917`), renamed and trimmed because a sheet works differently. The app still owns the open state and the sheet still asks before it closes; `on_cancel` is Windows's `on_close_request`. The rest of `DialogProps` has no AppKit meaning:

- `title`, `subtitle` and `footer`: a sheet has no title bar, and AppKit never draws a sheet window's title. The heading and the buttons are content, laid out with the stacks the app already uses. `Ui.button`'s `role` gives a sheet its default and cancel buttons (`platform/Ui.roc:151-154`).
- `size`: a sheet fits its content, as a window does.
- `dismiss_on_outside`: a click outside a sheet does nothing on macOS.
- `initial_focus` and `return_focus`: AppKit moves key focus into the sheet and back to the owner. An app that wants a particular field focused uses the engine's refs.

`presentation` is a two-tag signal where Windows takes `open : Signal(ctx, Bool)`, following the style guide's rule for closed sets.

## Host work

`Ui.sheet` builds an `Engine.when` over `presentation` whose shown branch is a `ui-sheet` element with a `label` attribute, a `cancel` listener and `content` as its child. The element takes no place in its parent's stack.

The host gives each mounted `ui-sheet` its own `NSWindow` with the same content arrangement a window has: a content view with the hover tracking area, the page scroll view, its document, and a top stack that holds the sheet's child (`host/Host.swift:86-126`, `host/Hover.swift:19-28`). The sheet's nodes stay in the one node tree, so events, templates and effects work inside a sheet as anywhere. After the batch's `sync` has sized the sheet to its content, within the room the owner's screen has, the host calls `beginSheet(_:completionHandler:)` on the window whose tree holds the element. When the element is removed the host calls `endSheet(_:)`. AppKit makes the sheet key, stops events to its owner while it is up, and queues a second sheet on the same window until the first ends.

Escape and Command-period reach the sheet window as `cancelOperation(_:)` when no `Cancel` button took the key (a `Cancel` button's key equivalent is Escape, `host/Views.swift:745`). The host dispatches `cancel` at the `ui-sheet` node, one engine turn. The sheet stays until the app sets `presentation` to `Dismissed`.

Four places in the host assume one window and must use the window a node's view is in:

- the key monitor ignores events from any window but `self.window` (`host/Host.swift:146-149`), so keymaps and `Ui.shortcut` would be deaf inside a sheet. A shortcut hears a key only when it is in the tree of the window that is key, so the owner's shortcuts are silent under its sheet;
- a focus command calls `window.makeFirstResponder` on the main window (`host/Host.swift:387`);
- `Ui.file_button` attaches its panel to the main window (`host/Files.swift:387`, `:428`); in a sheet the panel attaches to the sheet;
- `sync` lays out and sizes one window (`host/Views.swift:883-932`); a change inside a sheet lays out and resizes the sheet.

Everything runs on the main thread. No new symbols are expected in `host/interfaces.json`: `NSWindow` is in the catalog.

The requirement on the host's structure is a content arrangement that can be made more than once over parts of one node tree, with each node able to find its window. "Open several windows over one store with Ui.windows" needs the same thing, so the two should share it.

## Modelling

Quint. `models/window_ownership.qnt` gains the sheet; the first issue of this area to land creates the model. The new state is, for each mounted sheet, its owner window and whether it is attached or waiting behind another, and which window is key. The new actions are `mountSheet`, `beginSheet` (after the batch's `sync`), `cancelOperation`, `dispatchCancel`, `unmountSheet` (which ends it), `unmountOwner` and `keyDown`. It checks:

- `invNoOrphanedSheet`: an attached sheet has a live owner;
- `invSheetEndsBeforeOwnerCloses`: when a batch removes a window and its sheet together, the sheet is ended first;
- `invOneAttachedSheetPerWindow`: a window has one sheet attached, and the rest wait in the order they were mounted;
- `invKeysStayInKeyWindow`: a key reaches only shortcuts and keymaps in the key window's tree, so an owner hears none under its sheet;
- `invNoCancelAfterUnmount`: no `cancel` is dispatched at a sheet that has been removed;
- `invShownMatchesTreeAtRest`: when no turn is pending, a sheet is attached or waiting exactly when its element is mounted.

The witness runs are `presentCancelDismissTest`, `secondSheetWaitsTest`, `ownerRemovedUnderSheetTest`, `cancelRacesDismissTest` and `shortcutSilentUnderSheetTest`. `host/tests/WindowOwnershipModelTests.swift` gains the new actions and witness cases, driving the host's sheet bookkeeping without attaching a real sheet. Replay only: every transition is on the main thread. `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameters.

roc-star. This issue adds no suite. `Ui.sheet` has no logic of its own: it is one `Engine.when` and one element, covered by an `expect` in `platform/Ui.roc`. The checks on Contacts' New Contact form are that app's logic, in its own suite ("Polish contacts into an address book").

## Tests

A spec run shows no panels and waits on no animation (`host/Spec.swift:6-10`). There the host builds and lays out the sheet's window and does not attach it. Steps act on its controls directly, as they do on any control:

- a new locator `(sheet "New Contact")` finds a presented sheet by its label, and `(sheet)` finds the only one;
- `(dismiss (sheet "New Contact"))` delivers `cancel`, as Escape does. The step's name is the Windows runner's (roc-native-windows `docs/spec-runner.adoc:248-257`);
- while a sheet is presented, an action aimed at its owner's own controls fails the step, saying the window is under a sheet, as on Windows;
- a dump shows `(sheet "New Contact" :width W :height H …)` as the last node of its window.

The fixture app `tests/apps/windows` has the specs: a sheet holding a form is filled and submitted, another is cancelled, and a step on a control behind the sheet is expected to fail.

## Documentation

- `docs/ui.adoc`, a new "Sheets" section after "Alerts" (reference): the builder; that the sheet's content and its state exist only while it shows; that Escape asks through `on_cancel` and the app dismisses; that a sheet fits its content; that its owner takes no events and its shortcuts are silent; that a second sheet waits.
- `docs/windows.adoc` (how-to): a new section, "Collect input in a sheet", that walks through the sheet's state cell, a form and its two ways out, says when an alert is the better choice, and links to both references.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-sheet`. "Layout" and "Keys" (explanation): the second content arrangement and which window's tree hears a key.
- `docs/specs.adoc`, "Locators", "Steps" and "Dumps" (reference): the locator, `(dismiss …)` and the dumped form.
- Release notes: "`Ui.sheet` presents a sheet on a window."

## Examples

This issue ships with the fixture `tests/apps/windows` and no example of its own.

Its home is Contacts (`examples/contacts`). The feature is covered in the fixture, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", where New Contact and Edit open the form in a sheet, with Cancel on Escape and Save as the default button. This issue adds nothing to Contacts. The comments on that code say why the draft is state inside the sheet, so a cancelled form leaves nothing behind.

## Open questions

- The name. `Ui.dialog` would match Windows, and `Ui.sheet` says what a Mac user sees and has different props. I recommend `Ui.sheet`.
- A free-standing modal panel (`NSApp.runModal(for:)`) is left out. It blocks every window of the app, and the Windows dialog is owned by one window too. I recommend sheets only.
- Resizable sheets are left out of the first version. I recommend adding `resizing`, as on `Ui.window`, when a sheet holds a list that wants the room.

## References

- roc-native-windows: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc:884-917`, `platform/FluentOverlays.roc:2636`, `docs/spec-runner.adoc:237-259`.
- https://developer.apple.com/documentation/appkit/nswindow/beginsheet(_:completionhandler:)
- https://developer.apple.com/documentation/appkit/nswindow/endsheet(_:returncode:)
- https://developer.apple.com/documentation/appkit/nswindow/attachedsheet
- https://developer.apple.com/documentation/appkit/nsstandardkeybindingresponding/canceloperation(_:)
