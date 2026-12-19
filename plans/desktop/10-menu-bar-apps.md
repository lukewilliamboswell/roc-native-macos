---
title: Build menu bar apps that have no Dock icon
area: desktop
kind: feature
size: M
depends_on: ["Show a status item with a menu in the menu bar", "Hide a window without closing it, and show it again", "Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Develop inside an app bundle with `macos.roc dev --bundle`"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, platform/App.roc, platform/main.roc, host/App.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/window_ownership.qnt, host/tests/, tests/star/tool/, docs/tool.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/ui.adoc, docs/desktop.adoc, docs/architecture.adoc, docs/index.adoc, tests/apps/menubar]
---

An author can ship an app that lives in the menu bar: no Dock icon, no entry in the app switcher, a status item that is always there, a window that appears only when asked for, and a Quit item in its own menu. Today the host forces every app to be a regular Dock app (`host/App.swift:129`), the tool has no way to mark a bundle as an agent (`cli/App.roc:330-356`), and the only Quit is the one in the application menu (`host/App.swift:130-139`), which such an app does not show.

## Proposed API

One new text field in `macos.json`:

```json
{
  "name": "Menubar",
  "id": "com.example.menubar",
  "presence": "menu_bar"
}
```

`presence` is `"dock"`, the default, or `"menu_bar"`. It also gets the flag `--presence`, as every text field does (`cli/Meta.roc:71-76`). In `cli/Meta.roc` it decodes to `[Dock, MenuBar]`, and any other word is refused with the line it is on.

One new module, for the Quit a menu bar app must offer itself:

```roc
## The running app.
App := [].{

	## Quit as Command-Q does. A guard that holds quit is asked first,
	## so unsaved work can be saved or discarded.
	quit : () -> Engine.Command

	## Quit at once, for an app that has already asked.
	quit_now : () -> Engine.Command
}
```

```roc
quit_item : Ui.Command(_)
quit_item = {
	title: Engine.const("Quit Menubar"),
	on_run: Engine.handle(|_| [cells.quit_requested.update(|box| box.post({}))]),
}

Engine.on_post(cells.quit_requested.signal(), |_| [Engine.command(App.quit())], Engine.ignore({}))
```

The app shows and hides its window with the `visibility` prop of "Hide a window without closing it, and show it again": a menu bar app mounts its window `Hidden`, and its close handler writes `Hidden`.

Windows has no such mode: a tray app there keeps its taskbar button unless it hides its window. On macOS the Dock icon is a property of the bundle, read before the app runs, so it is declared in `macos.json`. The two commands are Windows' `Tray.quit` and `Tray.force_quit`. They move to a module of their own because a status item here is an element in `Ui`, and a Quit button in a window wants them too. `force_quit` becomes `quit_now`, since on macOS Force Quit is what the system does to an app that hangs.

## Host work

The tool writes `<key>LSUIElement</key><true/>` into `Info.plist` for `"menu_bar"` and nothing for `"dock"`, so today's bundles are unchanged byte for byte.

In the host, `Main.main` stops forcing `.regular`. It reads `LSUIElement` from the main bundle's info dictionary and sets the activation policy to `.accessory` when it is true and `.regular` otherwise. The host reads no environment variable for this. A bare program has no `Info.plist` and is a Dock app; an author develops a menu bar app with `roc macos.roc dev --bundle` ("Develop inside an app bundle with `macos.roc dev --bundle`"), whose bundle carries the key, and a spec asks for the mode in its own steps, which already travel in `ROC_SPEC`. Nothing else differs between the two policies: whether the window shows at launch and what its close button does are the app's `visibility` and `close`, in either mode.

`App.quit` and `App.quit_now` are service commands, with Windows' kinds 232 and 233, recorded in the allocations chapter. For `quit` the host calls `NSApp.terminate(nil)` on the main thread, after the batch that carried the command is applied. That goes through `applicationShouldTerminate`, so the held quit of "Let a window hear its close request, and hold quit while work is unsaved" applies. A held quit sends the close request to the window's handler whether or not the window is on screen, because a menu bar app's window is usually hidden when Quit is chosen; a handler that asks a question writes `Visible` first. `quit_now` sets a flag that makes `applicationShouldTerminate` answer at once, then terminates.

An accessory app has no menu bar of its own, so its application menu is not shown and Quit is reached from the status item's menu. An accessory app that mounts no status item and shows no window has no visible way to quit; the host logs a line on standard error when that is the state after mount.

No new catalog symbols are expected: `NSApplication.setActivationPolicy` is already called, and `terminate` is what the Quit item sends today. The user is asked nothing.

## Modelling

Quint: this issue extends `models/window_ownership.qnt` with the quit command against the guard and a hidden window.

- State added: `policy`, regular or accessory; `quit`, one of none, asked, held and forced.
- Actions added: `appQuit`, `appQuitNow`, and `dispatchCloseRequest` allowed for a window that is not on screen.
- Invariants: `invHeldQuitReachesHiddenWindow`, a quit held by a guard delivers a close request to a mounted window's handler even when that window is hidden; `invQuitNowNeverHeld`; `invPolicyChangesNoLifetime`, from equal states and equal actions a regular and an accessory app have exited or not alike; the existing `invNoDispatchAfterExit` and `invQuitHeldOnlyWithGuardAndHandler` still hold.
- Witness runs: `quitFromStatusMenuWhileHiddenTest`, no guard, the app exits; `guardedQuitShowsWindowAndAsksTest`, the handler writes `Visible`, the question is answered Discard, and `quit_now` ends the app; `quitNowUnderGuardTest`.

`host/tests/WindowOwnershipModelTests.swift` gains the same actions and witnesses.

These additions are replay only: every transition is on the main thread.

roc-star: this issue extends `tests/star/tool/`. `correctness.roc` gains: `presence` decodes to `MenuBar` for exactly `"menu_bar"` and to `Dock` for exactly `"dock"` or an absent field, and every other text is refused; `App.info_plist` holds `LSUIElement` exactly when the metadata says `MenuBar`. It adds no workload: the field is one word.

## Tests

`expect`s in `cli/Meta.roc` cover the field and its refusals, and `expect`s in `cli/App.roc` the exact plist text with and without it.

A new setup line `(presence menu-bar)` runs a spec as an accessory app. The fixture `tests/apps/menubar` is a small menu bar app with a status item, a window mounted hidden and a Quit item, and its spec covers: the window is hidden after mount (`expect-window hidden`), choosing "Show Window" in the status menu brings it on screen, closing it leaves the status item in place, and choosing Quit ends the run. A second spec holds the quit with a guard and expects the window on screen with its question. In a spec `terminate` ends the run as a spec's end does, so no real quit is needed.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/desktop.adoc`, "Build a menu bar app" (how-to): the four parts in order, the `presence` field, a status item, a window mounted hidden, and a Quit item that sends `App.quit`, with the code shown in the chapter because no example is a menu bar app. It says the status menu is the only place for Quit, since such an app shows no menu bar, and to develop with `roc macos.roc dev --bundle`, since a bare program has no `Info.plist`.
- `docs/tool.adoc`, "`macos.json`" (reference): the field and its two words. `docs/specs.adoc`, "Setup" (reference): the setup line.
- `platform/App.roc`, doc comments (reference): what `quit` and `quit_now` each do under a guard.
- `docs/ui.adoc`, "The window" (reference): one line on what differs for a menu bar app, linking to the how-to.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): where the activation policy is read, and the quit commands.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): 232 and 233.

Release notes: "`macos.json` takes `presence: \"menu_bar\"` for an app with no Dock icon, and the new `App.quit` and `App.quit_now` end an app from Roc."

## Examples

None. This issue ships with the fixture `tests/apps/menubar` and no example. Among the nine apps none is honestly a menu bar app: Stopwatch keeps its Dock icon and its window, and the others are document or browsing apps. The how-to in `docs/desktop.adoc` carries the code a reader copies, and the gate exercises that code through the fixture, whose source the how-to includes.

`App.quit` has a use outside menu bar apps, a Quit button or a status menu's Quit in an app that hides its window. Stopwatch's status menu gains Quit Stopwatch when both this issue and "Hide a window without closing it, and show it again" have landed, so its hidden window is never the only thing between the user and Quit.

## Open questions

- The field's name and words. I recommend `presence` with `dock` and `menu_bar`: it names where the app shows up, where `LSUIElement` names an implementation detail.
- The module's name. I recommend `App`, which leaves room for later facts about the running app. `Launch.quit` reads wrongly, and `Ui` holds elements.
- Whether a `--presence` flag is wanted. Every text field of `macos.json` gets a flag by one rule (`cli/Meta.roc:71-76`), so the field has one unless that rule gains an exception. I recommend leaving the rule alone: the flag costs nothing and one switch still carries the setting.
- Whether the mode should be switchable while the app runs, as some apps offer "Show Dock icon". I recommend not yet: it needs a command and a stored preference, and the bundle key covers the common case.

## References

- Windows: `platform/Tray.roc` (`quit`, `force_quit`), `docs/guide-desktop-integration.adoc` ("System tray icon and menu", the `visibility` and `on_minimize` props).
- https://developer.apple.com/documentation/bundleresources/information-property-list/lsuielement
- https://developer.apple.com/documentation/appkit/nsapplication/activationpolicy-swift.enum
- https://developer.apple.com/documentation/appkit/nsapplication/terminate(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminate(_:)
