---
title: Present a sheet on a window with Ui.sheet
area: windows
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/app/Host.swift, host/window/WindowHost.swift, host/window/Views.swift, host/app/App.swift, host/window/Keys.swift, host/window/Hover.swift, host/effects/Files.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/core/TurnQueue.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift, tests/apps/windows/]
---

An app can show a form or options panel in a sheet attached to its window: "New Contact", "Export…", or document settings. Today an app has one window and nothing modal (`Files` sheets in `host/effects/Files.swift` are the only `beginSheetModal` calls), and `WindowHost` manages one window's content arrangement.

## Proposed API

```roc
## Whether a sheet is attached to its owner window.
SheetPresentation : [Presented, Dismissed]

## A sheet: when it shows, what Escape does, and an optional label for specs
## and accessibility.
SheetProps(ctx) := {
	presentation : Signal(ctx, SheetPresentation),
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
	{
		presentation: cells.adding.signal(),
		on_cancel: Engine.does([cells.adding.set(Dismissed)]),
		label: Engine.const("New Contact"),
	},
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

This is the macOS form of `Ui.dialog` on Windows (`roc-native-windows/platform/Ui.roc`), renamed and trimmed for sheets. The app still owns the open state and handles Escape via `on_cancel`; `SheetPresentation` uses the closed union `[Presented, Dismissed]` instead of `Bool`. Other `DialogProps` fields are omitted because AppKit sheets have no title bar (`title`, `subtitle`, `footer`), size to their content (`size`), and ignore clicks outside the sheet (`dismiss_on_outside`). Focus returns to the opener via AppKit (or `KeyFocus` fallback if removed), and explicit initial focus uses engine refs.

## Host work

`Ui.sheet` builds an `Engine.when` over `presentation` whose shown branch is a `ui-sheet` element with a `label` attribute, a `cancel` listener, and `content` as its child. The element takes no room in its parent's stack (`shownNode` skips it). A `ui-sheet` nested inside another `ui-sheet`, or holding more than one view-bearing child, is a `fatal` error naming `Ui.sheet`.

Each mounted `ui-sheet` gets a monotonic `sheetID: UInt64` and a sheet `WindowHost` / `HostWindow` (`NSWindow`) with `sheetWindow.isReleasedWhenClosed = false` set immediately after construction (preventing double-release under ARC when ended/closed) and the same content layout (`ContentView` hover tracking area, `page` scroll view, `document` flipped view, and top stack holding `content`, without a status bar). Nodes stay in `Host`'s one node tree so events, templates, and effects work inside a sheet. After the batch's `sync` sizes the sheet to its content within the owner screen's `windowRoom()`, the host calls `ownerWindow.beginSheet(sheetWindow, completionHandler:)` on `@MainActor`.

Re-entrancy, `TurnQueue`, and teardown rules:

- `NSWindow.beginSheet(_:completionHandler:)` attaches non-blockingly, so `TurnQueue` continues processing timer, HTTP, and worker turns on `@MainActor` while the sheet is open.
- Sheet `Escape` and `⌘.` routing: a sheet `HostWindow` overrides `performKeyEquivalent(with:)` to let `super.performKeyEquivalent(with:)` run first (so a `Cancel` button with `keyEquivalent == "\u{1b}"` consumes `Escape`), and otherwise handles `⌘.` and unhandled `Escape` (when the active text editor has no marked text, `!hasMarkedText()`) by calling `cancelOperation(self)` and returning `true`. It also overrides `keyDown(with:)` to call `interpretKeyEvents([event])` so `Escape` translates into `cancelOperation(_:)` even when a non-text control or the sheet window itself is first responder. In `cancelOperation(_:)`, if `sheetID` is still active and mounted, the host dispatches `cancel` at the `ui-sheet` node through `Host.send` (which queues in `TurnQueue` if `applying` is true). The sheet remains up until the app sets `presentation` to `Dismissed`.
- When `ui-sheet` unmounts (`REMOVE` or `CLEAR`), the host marks `sheetID` retired *before* calling `ownerWindow.endSheet(sheetWindow)` (with `sheetWindow.orderOut(nil)`), so a synchronous completion callback never dispatches a late `cancel` or double-disposes.
- When a batch unmounts both an owner window and its sheet, or on `Host.retire()` (`reload()`) / `Host.stop()`, all attached and queued sheets end first (`invSheetEndsBeforeOwnerCloses`) before closing the owner `NSWindow`.
- AppKit queues a second sibling `ui-sheet` on the same owner window until the first ends (`invOneAttachedSheetPerWindow`).

Four places route through `Host.window(of:)` / `event.window` instead of a single window:

- `Host.keyMonitor` (`host/app/Host.swift` / `host/window/Keys.swift`) matches `event.window` to its `WindowHost` (including sheet windows). A shortcut or keymap fires only when its enclosing window (`ui-window` or `ui-sheet`) is the key window, silencing the owner's shortcuts under a sheet (`invKeysStayInKeyWindow`).
- `REF` focus (`host/app/Host.swift`) calls `makeFirstResponder` on the target view's own `NSWindow`.
- `Files` open and save panels (`host/effects/Files.swift`) attach to the `NSWindow` of the `ui-file-button` (or main/sheet window) that triggered them.
- `WindowHost.sync` (`host/window/WindowHost.swift` / `host/window/Views.swift`) lays out and resizes only dirty windows (owner or sheet).

Everything runs on `@MainActor`. No new symbols join `host/interfaces.json` (`NSWindow` is already in the catalog).

## Modelling

Quint: `models/window_ownership.qnt` (`module window_ownership_rules` + `module window_ownership`, replay only on `@MainActor`) extends the alert model with sheets.

- State added: for each mounted sheet, its `sheetID`, owner window, status (`Waiting`, `Attached`, `Retired`), and which window is key.
- Actions added (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `mountSheet`, `beginSheet` (after batch `sync`), `cancelOperation`, `dispatchCancel`, `unmountSheet`, `unmountOwner`, and `keyDown`.
- Invariants added:
  - `invNoOrphanedSheet`: an attached sheet has a live owner window.
  - `invSheetEndsBeforeOwnerCloses`: when a batch removes a window and its sheet together, the sheet ends first.
  - `invOneAttachedSheetPerWindow`: a window has at most one sheet attached; others wait in mount order.
  - `invKeysStayInKeyWindow`: a key reaches only shortcuts and keymaps in the key window's tree.
  - `invNoCancelAfterUnmount`: no `cancel` is dispatched at a sheet removed or retired.
  - `invShownMatchesTreeAtRest`: when no turn is pending, a sheet is attached or waiting iff its element is mounted.
- Witnesses: `presentCancelDismissTest`, `secondSheetWaitsTest`, `ownerRemovedUnderSheetTest`, `cancelRacesDismissTest`, `shortcutSilentUnderSheetTest`.
- Host test: `host/tests/WindowOwnershipModelTests.swift` replays generated traces against the host's sheet bookkeeping without attaching real panels, restates all five witness runs, runs a seeded random walk, and verifies `sheetWindow.isReleasedWhenClosed == false` as well as `Escape` and `⌘.` routing via `performKeyEquivalent(with:)` and `keyDown(with:)` (`interpretKeyEvents`) when a button or the window is first responder (while yielding to a `Cancel` button or active IME marked text).

roc-star: none. `Ui.sheet` builds one `Engine.when` and one `Engine.element` with no custom codec beyond string attributes; `platform/Ui.roc` covers it with `##`-documented `expect`s, and Contacts' New Contact form validation is tested in `examples/contacts/tests/star/`.

## Tests

A driven run (`Settings.current.alerts == false` / `Settings.current.screen == .virtual`, `host/driver/Spec.swift`) builds and lays out the sheet's `WindowHost` without calling `beginSheet` or waiting on animations:

- `(sheet "New Contact")` finds a presented sheet by exact `label`; `(sheet)` finds the single presented sheet (failing with count/candidates if 0 or > 1).
- `(dismiss (sheet "New Contact"))` (and `(dismiss (sheet))`) dispatches `cancel`, matching Escape; fails cleanly if no sheet matches.
- While a sheet is presented on a window, any action aimed at controls owned by the underlying window (outside the sheet) fails the step, saying the window is under a sheet.
- A dump includes `(sheet "New Contact" :width W :height H …)` (omitting the label string when `""`) as the last node of its owner window (`host/driver/Dump.swift`).

`tests/apps/windows` adds specs: submitting a form in a sheet, dismissing via `(dismiss ...)`, blocking interaction behind the sheet, stacking two sibling sheets (second waits until first closes), and fatal error on a nested `ui-sheet`. `platform/Ui.roc` adds `##`-documented `expect`s for `sheet` attributes (`label`, `cancel` listener, `when` branch).

## Documentation

- `docs/ui.adoc`, new "Sheets" section after "Alerts" (reference): `Ui.sheet`, `SheetProps`, `SheetPresentation`, transient child state lifecycle, Escape/`on_cancel`, content-fit sizing, blocking of owner controls/shortcuts, and sheet queuing. Add `sheet` row to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Collect input in a sheet", walking through a state cell, form, Cancel/Submit paths, and when to prefer `Ui.alert`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference table): `ui-sheet`. "Layout" and "Keys" (explanation): sheet `WindowHost`, `isReleasedWhenClosed = false`, `performKeyEquivalent(with:)` / `keyDown(with:)` `Escape`/`⌘.` routing to `cancelOperation(_:)`, and key-window scoping.
- `docs/specs.adoc`, "Locators", "Steps", and "Dumps" (reference): `(sheet ...)`, `(dismiss ...)`, owner blocking rule, and the dumped form.
- Release notes: "`Ui.sheet` presents a sheet on a window."

## Examples

This ships with `tests/apps/windows` and no example edit here. Contacts (`examples/contacts`) adopts it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", putting New Contact and Edit in a sheet with comments explaining why transient draft state lives inside the sheet.

## Decisions

The builder is named `Ui.sheet` rather than `Ui.dialog`, because macOS sheets attach to an owner window without a title bar and differ materially from Windows dialogs. Only window-attached sheets are supported, with no app-blocking `NSApp.runModal(for:)` panels, so other windows remain responsive. `SheetProps` omits `resizing` initially because sheets fit their content within screen room; adding a defaulted `resizing` field later will not break callers. Every sheet `HostWindow` sets `isReleasedWhenClosed = false` immediately after construction so ARC owns its lifetime safely, and overrides both `performKeyEquivalent(with:)` (for `⌘.` and unhandled non-IME `Escape`) and `keyDown(with:)` (`interpretKeyEvents([event])`) so `Escape` and `⌘.` reliably reach `cancelOperation(_:)` even when a non-text control or the sheet window is first responder.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `SheetPresentation`, `SheetProps`, and `sheet` with `##`-documented `expect`s.
- [ ] Host gives each mounted `ui-sheet` a `WindowHost`/`HostWindow` with `sheetWindow.isReleasedWhenClosed = false` set immediately after construction, attaches it via `beginSheet(_:completionHandler:)`, overrides `performKeyEquivalent(with:)` (handling `⌘.` and unhandled non-IME `Escape`) and `keyDown(with:)` (`interpretKeyEvents([event])`) to route to `cancelOperation(_:)`, routes keys, `REF` focus, `Files` panels, and `sync` by `Host.window(of:)` / `event.window`, retires `sheetID` before `endSheet`, ends sheets before closing an owner window, and rejects nested `ui-sheet`s with `fatal`.
- [ ] `models/window_ownership.qnt` passes `quint test` and `quint run --mbt` (all sheet invariants and 5 witnesses); `host/tests/WindowOwnershipModelTests.swift` passes trace replay, witnesses, sheet `Escape`/`⌘.` routing tests, and seeded walk under plain, ASan, and TSan builds.
- [ ] `cli/Spec.roc` (copied to `scripts/src/Spec.roc`), `host/driver/Spec.swift`, and `host/driver/Dump.swift` implement `(sheet ...)`, `(dismiss ...)`, owner-blocking checks, and sheet dumps; `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/ui.adoc` ("Windows and dialogs"), `platform/Ui.roc` (`Ui.dialog`), `docs/spec-runner.adoc`.
- `NSWindow.beginSheet(_:completionHandler:)`: https://developer.apple.com/documentation/appkit/nswindow/beginsheet(_:completionhandler:)
- `NSWindow.endSheet(_:returnCode:)`: https://developer.apple.com/documentation/appkit/nswindow/endsheet(_:returncode:)
- `NSWindow.attachedSheet`: https://developer.apple.com/documentation/appkit/nswindow/attachedsheet
- `NSWindow.isReleasedWhenClosed`: https://developer.apple.com/documentation/appkit/nswindow/isreleasedwhenclosed
- `NSStandardKeyBindingResponding.cancelOperation(_:)`: https://developer.apple.com/documentation/appkit/nsstandardkeybindingresponding/canceloperation(_:)
