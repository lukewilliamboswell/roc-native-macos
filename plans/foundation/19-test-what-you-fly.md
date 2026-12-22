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

Read from the source. No bug has been traced to one of these yet. The first row can hide one that its own comment describes.

Worst first:

| # | What | In a spec | What specs miss |
|---|---|---|---|
| 1 | Menu shortcuts (`Menus.performKeyEquivalent`, `Keys.swift`) | Uses the shortcut that the app declared, skips `menu.update()`, and ignores items that are not the app's | AppKit can change a shortcut when the menu is installed, for example when a system item has it. The spec passes and the key does nothing for a person |
| 2 | Popovers (`PopoverHost.sync`) | Never shown. Can be dismissed with no anchor | Anchoring, the popover's window and key loop, native dismissal |
| 3 | Sheets (`Sheets.swift`) and alerts (`Alerts.swift`) | The queue runs, but no sheet or alert opens. Its answer is dispatched directly | The order in which AppKit ends one sheet and begins the next, default and cancel keys, focus on return |
| 4 | Quitting and closing (`WindowLifecycle.swift`, six branches) | Calls `shouldTerminate` and exits. No reply to `terminate`, and `post` in place of `MainActorHop.post` | The nested run loop of `terminate`, and the reply that AppKit waits for |
| 5 | Showing and activating a window (`DocumentWindows.swift`, four branches) | `orderFrontRegardless` and a direct call to `becameMain`. Skips `refit` | Key and main status from AppKit, the second fit after ordering, which window follows a closed one |
| 6 | Window states (`WindowHost.simulatesPresentation`) | Sets the frame and state itself | `miniaturize`, `zoom`, `toggleFullScreen` and their callbacks |
| 7 | Saving and choosing files (`FileService.swift`) | A save is dropped unless `ROC_SAVE_DIR` is set. A click on a file button fails the step | The write itself, by default, and the panel's place in the queue of sheets |
| 8 | Token fields (`TokenField.reconcile`, `TokenFieldKind`) | Does not take focus back after a correction. Gives AppKit no completions | Editing after the app refuses a token, and the completion menu |
| 9 | Saved layout (`Split.setAttribute`, `Lists.swift`) | `remember` is ignored, and saved columns are not restored | All of restoring. Storage is already empty in a spec, so the branch is not needed |
| 10 | Colour wells and combo boxes (`ColorWellKind`, `TextFieldKind`) | Mouse, space and `performClick` do nothing. Arrow keys fail the step | Keyboard use of both controls |
| 11 | Surfaces (`DrawingSurface.updateTicking`, `SurfaceRenderer.choice`, `MetalRenderer.program`) | Draws hidden windows, with Core Graphics, and compiles shaders at once | The Metal renderer unless a step asks for it, a shader that arrives late, `nextDrawable`, the copy to a drawable, presenting and its lag, skipped frames, and a surface whose frame Metal never reports |
| 12 | Announcements (`Host.swift` 948) | Kept in a list | The post to AppKit |
| 13 | Recorded input (`Host.swift` 378 and 390) | Not recorded | Nothing the app sees. The recorder should take a step as its input |
| 14 | Window title (`DocumentWindows.swift` 11) | "Roc" in place of the app's name | The default title |

These are edges already, and stay as sources of values: the clock and environment at mount, media queries, the time zone, storage in memory, the scripted pointer, the manual frame clock, the fixed screen and scale, held HTTP requests and timers, and the manual audio clock. The fatal alert is also one: a spec reports the message on standard error.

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

- No source has a property that says which one it is. `Host`, `WindowHost` and the element kinds hold no `SpecSteps`, and `Settings` loses `spec`.
- `driver/` owns the spec's sources and calls the host as AppKit does: through actions, delegate methods and events.
- Sheets, alerts, popovers and menus lose their branch altogether. Their windows open, off the person's screen and without activating the app. Find out first whether AppKit presents a sheet, a popover and a miniaturized window for an app that is never active. Where it does not, the edge is the call to AppKit and the callbacks it would make, behind one of the sources above, and a host test runs the live one.
- A file panel is an answer from a person, so its edge is the panel. The write after it is always real, into the spec's own folder.

Do this one row at a time, in the order of the table. Each removes its branch and adds the spec that was not possible before.

## The check

`SpecSteps` and the spec's sources move to a module of their own, `HostDriver`. It imports `RocHost`, and `RocHost` does not import it, so product code that names a spec does not compile. `HostModules.host` already holds each module to the imports in its `sees` list. There is no list of exceptions. The module comes with the last row, since it cannot be split off before.

## Modelling

The Quint models of sheets, popovers and lifecycle describe native callbacks. Check that their replays use the live sources, and extend the lifecycle model with the reply to `terminate`.

## Tests

- A spec in which a shortcut that the menu bar already uses reports what a person gets.
- Specs for a popover's dismissal, two sheets in a row, quitting with an edited window, a restored split and column layout, a refused token, and combo box arrow keys.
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
- [ ] No spec brings a window to the front of a person's screen or takes keyboard focus.
- [ ] An app cannot tell a spec from a launch by its boot facts.
- [ ] Each bug found on the way has a spec that fails without its fix.
