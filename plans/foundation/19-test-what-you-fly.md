---
title: Run the same host code in a spec as for a person
area: foundation
kind: refactor
size: L
depends_on: []
needs_roc_signals_release: no
touches: [host/core/Settings.swift, host/driver/, host/app/, host/window/, host/elements/, host/effects/, host/drawing/, host/abi/Engine.swift, host/tests/, cli/Spec.roc, scripts/src/HostModules.roc, tests/apps/, docs/conventions.adoc, docs/test.adoc, docs/specs.adoc, docs/architecture.adoc]
---

A spec that passes shows that the app works for the person who uses it. Today the host asks "is this a spec?" in the middle of its own work and takes another path, so specs pass over code that users run. After this change only the [edges](../../docs/conventions.adoc#test-what-you-fly) differ, and the compiler refuses a new branch.

## Where the paths part today

Read from the source. No bug has been traced to one of these yet. A menu shortcut was the worst, and is fixed: a spec ran the app's command for a key that AppKit gives to Hide or Quit.

Worst first:

| # | What | In a spec | What specs miss |
|---|---|---|---|
| 1 | Popovers (`PopoverHost.sync`) | Never shown. Can be dismissed with no anchor | Anchoring, the popover's window and key loop, native dismissal |
| 2 | Sheets (`Sheets.swift`) and alerts (`Alerts.swift`) | The queue runs, but no sheet or alert opens. Its answer is dispatched directly | The order in which AppKit ends one sheet and begins the next, default and cancel keys, focus on return |
| 3 | Quitting and closing (`WindowLifecycle.swift`, six branches) | Calls `shouldTerminate` and exits. No reply to `terminate`, and `post` in place of `MainActorHop.post` | The nested run loop of `terminate`, and the reply that AppKit waits for |
| 4 | Showing and activating a window (`DocumentWindows.swift`, four branches) | `orderFrontRegardless` and a direct call to `becameMain`. Skips `refit` | Key and main status from AppKit, the second fit after ordering, which window follows a closed one |
| 5 | Window states (`WindowHost.simulatesPresentation`) | Sets the frame and state itself | `miniaturize`, `zoom`, `toggleFullScreen` and their callbacks |
| 6 | Saving and choosing files (`FileService.swift`) | A step answers a save in place of the panel, and the host writes the file as it ships. A click on a file button fails the step | The panel, and its place in the queue of sheets |
| 7 | Token fields (`TokenField.reconcile`, `TokenFieldKind`) | Does not take focus back after a correction. Gives AppKit no completions | Editing after the app refuses a token, and the completion menu |
| 8 | Remembered window frames (`WindowHost.init`, `frameStorage`) | Saved in local storage by the host | AppKit's autosave, which saves and restores the frame for a person. Both should use local storage, as splits and columns do |
| 9 | Colour wells and combo boxes (`ColorWellKind`, `TextFieldKind`) | Mouse, space and `performClick` do nothing. Arrow keys fail the step | Keyboard use of both controls |
| 10 | Surfaces (`DrawingSurface.updateTicking`, `SurfaceRenderer.choice`, `FrameClock.settled`) | Draws hidden windows, with Core Graphics, or with Metal into an image in place of the layer. Waits for each frame, each shader and, when a step asks for Metal, its setup | The Metal renderer unless a step asks for it. `nextDrawable`, the copy into a drawable, presenting and its lag, and skipped frames, which only host tests cover. A frame drawn while a shader compiles |
| 11 | Announcements (`Host.swift` 948) | Kept in a list | The post to AppKit |
| 12 | Recorded input (`Host.swift` 378 and 390) | Not recorded | Nothing the app sees. The recorder should take a step as its input |
| 13 | Keys chosen in System Settings (`Main.swift` 43) | Turned off, so that a spec has the same keys on every Mac | A key that a person gave to another menu item. The boot source supplies the chosen keys, none unless setup gives one with `(menu-key "Hide" "cmd+j")` |

How many answers of services share a turn is one more value at the edge. The host runs the same code, with a limit of one answer in a spec, because which answers are ready together depends on the Mac. The answers that `(hold-worker-replies)` holds and the intervals of `(tick-interval MS)` arrive together, without a limit, as they do in the app. `policies` of `tests/apps/workers`, the specs of Mandelbrot and `answers` of `bench/app` cover that.

These are edges already, and stay as sources of values: the clock and environment at mount, media queries, the time zone, storage in memory, the scripted pointer, the manual frame clock, the fixed screen and scale, held HTTP requests and timers, and the manual audio clock. The fatal alert is also one: a spec reports the message on standard error.

The host tests have branches of their own: 57 `HOST_TEST` conditions in 24 files under `host/`, so a test compiles another host than the one that ships. Most add a counter, a hook or a helper for one test. Replace each with a value that the test supplies through a source, or with a package function that the product uses too. Then the tests and the development host can share one build of the modules.

A key press takes the same path for a menu item, and still differs in these ways:

- `press` sends fixed ANSI key positions, so a shortcut on another keyboard layout is not tested.
- AppKit reads the person's own key bindings, `~/Library/KeyBindings/DefaultKeyBinding.dict`, in a spec too. A key in a text view can then run another command than on a Mac without that file, and the spec's result differs. Apple's page on the text system's defaults names none that turns the file off, so the way to give a spec the standard bindings is still to be found.
- Paste is available when the person's clipboard has text, because the text view that answers reads it. Give the spec's window a pasteboard of its own.
- With a sheet open, `press` looks for a target in the sheet and then in the app. AppKit also looks in the main window behind it.
- A key in a popover goes to its owner's window, because the popover is not shown. A `Ui.shortcut` there is also judged by that window: whether Close Window has its key depends on the owner and not on the popover. Judge it by the popover's own window once that is shown.
- `models/key_dispatch.qnt` does not have the search for Reload after the document's shortcuts. Add it, with the replay, so that the order is checked for a development session too.

## How an app could tell

The app has no arguments to read, and the host refuses a declared `ROC_` variable. These differences remain:

- The clock starts at 0, in 1970. Start it at a fixed, ordinary date.
- Only the variables from setup exist, so `HOME` is missing. Give declared names that every launch has a fixed value.
- Languages come from the Mac. A result can then differ between two Macs. Add `(languages "en-US" …)` to setup, with `en-US` when it is absent.
- With the manual audio clock, `Audio.Status` has no output device and no latency. Supply a device with a fixed name and latency.

## Design

`Edges` is a value that `Main` makes once, live or from the spec, and passes to the few places that receive something from outside:

```swift
struct Edges {
    let clock: any ClockSource
    let boot: any BootSource          // environment, languages, time zone, media
    let storage: any StorageSource
    let transport: any HttpTransport
    let pointer: any PointerSource
    let frames: any FrameSource
    let screen: any ScreenSource      // size, scale, window states
    let panels: any PanelSource       // the answer of an open or save panel
    let application: any ApplicationSource  // activate and terminate
}
```

- `MenuCommands` is the pattern to follow. The host finds the menu item for a key in one way, and only the last call, to AppKit or to a spec's window, has two sources.
- No source has a property that says which one it is. `Host`, `WindowHost` and the element kinds hold no `SpecSteps`, and `Settings` loses `spec`.
- `driver/` owns the spec's sources and calls the host as AppKit does: through actions, delegate methods and events.
- Sheets, alerts and popovers lose their branch altogether. Their windows open, off the person's screen and without activating the app. Find out first whether AppKit presents a sheet, a popover and a miniaturized window for an app that is never active. Where it does not, the edge is the call to AppKit and the callbacks it would make, behind one of the sources above, and a host test runs the live one.
- A file panel is an answer from a person, so its edge is the panel. The write after it is always real, into the spec's own folder.

Do this one row at a time, in the order of the table. Each removes its branch and adds the spec that was not possible before.

## The check

`SpecSteps` and the spec's sources move to a module of their own, `HostDriver`. It imports `RocHost`, and `RocHost` does not import it, so product code that names a spec does not compile. `HostModules.host` already holds each module to the imports in its `sees` list. There is no list of exceptions. The module comes with the last row, since it cannot be split off before.

## Modelling

The Quint models of sheets, popovers and lifecycle describe native callbacks. Check that their replays use the live sources, and extend the lifecycle model with the reply to `terminate`.

## Tests

- Specs for a popover's dismissal, two sheets in a row, quitting with an edited window, a refused token, and combo box arrow keys.
- A Checksum spec that holds the file service's work at its edge, edits a dropped file with `rewrite-scratch`, then lets the digest run. Today the digest starts as the file arrives, so such a spec would depend on timing.
- A host test for each live source.
- `BootEnvironmentTests.appCannotTellASpec` covers languages, the clock and the usual variables.

## Performance

- **What can grow:** nothing with the app's data. Presenting real sheets and popovers adds AppKit's cost to the specs that open them.
- **Record:** the starter's `problem`, the fixture specs with sheets, alerts and popovers, and Counter's `increment`, before and after.
- **Expected cost:** no allocation or layout pass more in a turn that presents nothing. A turn that presents something shows the cost that users already pay. If that is over its target it is a finding, not a reason to go back.
- **Look for:** a source asked again for each view or row, and a wait on an animation. Presentation takes no longer in a spec than the queue needs.
- **Smoke time:** one more module to compile, and only when it or something it imports changes.
- **Queries:** `turns`, `syncs`, `findings`, and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Documentation

`docs/conventions.adoc` ("Test what you fly") and `docs/test.adoc` lose the paragraphs on what is not true yet. `docs/specs.adoc` gains the new setup forms. `docs/architecture.adoc` describes the edges.

## Acceptance criteria

- [ ] Each row of the table is gone, or is an edge that supplies a value.
- [ ] `host/driver/` is a module that `RocHost` does not import.
- [ ] No source under `host/` outside `host/tests/` names `HOST_TEST`.
- [ ] No spec brings a window to the front of a person's screen or takes keyboard focus.
- [ ] An app cannot tell a spec from a launch by its boot facts.
- [ ] A shortcut in a popover is judged by the popover's own window, and a spec shows it with the key of Close Window.
- [ ] A text view in a spec has the standard key bindings, whatever file the person keeps.
- [ ] The key model covers Reload, which hears a key after every command of the app, and its replay passes.
- [ ] A Checksum spec shows "Changed or unreadable" for a file that `rewrite-scratch` edited before its digest was read, the same on every run.
- [ ] Each bug found on the way has a spec that fails without its fix.
