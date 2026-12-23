---
title: Order the windows of one turn as a group
area: foundation
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [host/app/DocumentWindows.swift, host/window/WindowHost.swift, host/observatory, observatory/queries, bench/app, docs/captures.adoc]
---

Opening or closing many windows in one turn costs the same for each window. Today each costs more the more windows there are. The priority is low, because few apps show that many windows.

## The cause

`presentDocuments` orders each new window in with a call of its own, and `closeDocument` closes each window with a call of its own. AppKit brings its order of all the app's windows up to date in each of those calls, so a turn that opens or closes n windows walks a list of up to n windows n times. The path is `-[NSWindow _doOrderWindow:]`, `-[_NSCGSWindowOrdering isWindowOrderedIn:]`, `_NSCGSWindowOrderingApplyOperationsToWindows`.

In samples of the main thread with 384 windows, 730 of 773 samples of opening were in `_doOrderWindow:`, and 697 of 777 of closing. In `bench/app`'s `windows` scenario the time of both turns grows with about the square of the windows or faster. The engine's part and its allocations grow in proportion, so no count shows this today.

Opening also costs much more of the main thread's own time for each window than closing does. A bare AppKit program spends part of that on making a window (see [the first window](20-show-the-first-window-within-its-target.md)). Which part is the host's isn't known. So `findings` holds a turn that closes a window to the usual time for what the thread itself works, and one that opens a window only to the longer time of `mount or window`.

## The change

* The host collects the windows that one turn opens and closes, and orders them in one step at the end of the turn. Their order on the screen and the key window stay as they are now.
* First find what public AppKit offers for it, with a small AppKit program that has no host code. If AppKit has no way to order several windows at once, report that program to Apple, and make the plan about what is left: ordering in only the windows that can be seen.
* The capture records how many times a turn orders windows, as `window-order` in `sync_work`.
* Measure how much of opening a window is the host's own work, beside that program, and move or remove what is. Then `findings` holds a turn that opens a window to the same time as one that closes it.

## Tests

* `windows` in `bench/app` bounds `window-order` for `Toggle` at each of its sizes.
* A host test opens and closes several windows in one turn, and checks their order and the key window.

## Performance

- **What can grow:** the windows that one turn opens or closes, and those that are already open. A turn that changes no window must not order any.
- **Record:** `bench/app`'s `windows` scenario at 3, 12 and 48 windows, and once by hand at 128, where the turn is a freeze today. For ordinary use, the spec of an example that opens a second window.
- **Expected cost:** `window-order` is one for a turn that opens or closes windows, whatever their number, and none for any other turn. If AppKit has no way to order a group, it is one for each window that changed, and the pull request says so. The other counts of the scenario stay as they are.
- **Look for:** ordering a window that is already where it should be, asking AppKit whether a window is ordered in between two changes, which makes it apply the first, and a layout of every window for each one that opens.
- **Queries:** `growth`, `syncs` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, with `window-order` bounded in the spec.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
