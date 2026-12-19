---
title: Remember a window's frame between launches
area: windows
kind: feature
size: S
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Views.swift, host/Boot.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/todos, docs/ui.adoc, docs/windows.adoc, docs/specs.adoc, docs/architecture.adoc, models/window_frame.qnt, tests/star/window, tests/apps/windows]
---

A window can reopen where the user left it, at the size they left it, with one prop and no storage code in the app. Today the window opens centred at its content's size on every launch (`host/App.swift:24-28`, `:42`). The host sets no frame autosave name and saves no frame (neither `setFrameAutosaveName` nor `frameDescriptor` appears in `host/`).

## Proposed API

```roc
WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	frame : [Forget, Remember(Str)] ?? Forget,
}
```

```roc
Ui.window({ frame: Remember("main") }, content)
```

`Remember(name)` saves the window's frame under `name` whenever the user moves or resizes it, and applies the saved frame when the window next opens. A saved frame wins over `startup.position` and `startup.size`, which place the window the first time. Two open windows must not share a name.

This differs from Windows on purpose. There the host reports each settled placement through `on_placement_change`, and the app encodes it, writes it to local storage, reads it back at boot and passes it to `startup`, about 30 lines of Roc (roc-native-windows `docs/guide-desktop-integration.adoc:283-344`). AppKit already saves and restores a named window's frame in the user defaults, so the macOS prop is the name alone. `WindowPlacement`, `decode_window_placement` and `on_placement_change` are not ported.

## Host work

`Ui.window` sends a `frame-name` attribute, absent for `Forget`. The name is read once when the `ui-window` element is mounted. An empty name, or a name another open window holds, is a fatal error naming the prop.

Outside a spec the host calls `setFrameAutosaveName(_:)` before the window is shown. AppKit then restores the saved frame and saves it again on every move and resize. The host treats a restored frame as a resize the user made: the next `sync` keeps the position and applies its usual rules to the size, so a `FitContent` window with no scroll area returns to its content's height and any window stays at or above its minimum (`host/Views.swift:918-924`). AppKit's own constraint only keeps a restored window's top edge on a screen, so the host also moves the frame into the visible frame of the nearest screen, as it does for `startup.position: At`.

A spec run must not read or write the person's saved settings (`host/Spec.swift:6-10`, `host/Boot.swift:45-53`). There the host does not set an autosave name. It keeps the window's `frameDescriptor` string in the store local storage uses, in memory or in the `ROC_STORAGE_SUITE` suite, under the frame's name in a namespace of the host's own, and applies it with `setFrame(from:)`.

The host also sets `isRestorable` to `false` on its windows. A titled window is restorable by default, and Apple's documentation says such a window should name a restoration class; the host has none, and the frame autosave covers what this feature needs.

Everything runs on the main thread. No new symbols are expected in `host/interfaces.json`.

This needs nothing from the host's structure beyond a window that a `ui-window` node configures.

## Modelling

Quint. `models/window_frame.qnt` gains the remembered frame. The new state is the saved frame for each name, the screens attached, whether the run is driven, and a count of writes to the person's user defaults. The new actions are `restoreFrame` (at mount, before `startup`), `saveFrame` (a move or resize), `detachScreen` and the `reload` the model already has. It checks:

- `invRestoredFrameOnScreen`: a restored window is inside the visible frame of an attached screen;
- `invRestoredSizeWithinLimits`: a restored size is taken through the same limits as a user's resize;
- `invSavedFrameWinsOverStartup`: `startup.position` and `startup.size` apply only when no frame is saved under the name;
- `invOneWindowPerName`: two open windows never hold one name;
- `invDrivenRunNeverWritesDefaults`: a driven run reads and writes only the spec's own storage.

The witness runs are `firstLaunchUsesStartupTest`, `secondLaunchRestoresTest`, `savedOnDetachedScreenOpensOnScreenTest`, `savedSmallerThanContentGrowsTest` and `reloadRestoresTest`. `host/tests/WindowFrameModelTests.swift` gains the new actions and witness cases, run against the real restore rule with frames given as strings. Replay only: every transition is on the main thread.

roc-star. `tests/star/window/correctness.roc` gains the `frame` prop: `Remember(name)` sends `frame-name` with exactly the name for any generated non-empty name, and `Forget` sends no attribute. `tests/star/window/perf.roc` gains the word over names of 64 to 65,536 bytes with `max_growth: Linear`.

## Tests

One new spec step, named as on Windows (roc-native-windows `docs/guide-desktop-integration.adoc:362`): `(move-window X Y)`, which moves the window as the user would. The existing `(window-size W H)` (`docs/apps.adoc:937`) already resizes it. Both save the frame of a window that remembers one.

A spec keeps frames in the storage it already uses for local storage, in memory or in the `ROC_STORAGE_SUITE` suite (`host/Boot.swift:45-53`), so it needs no user defaults and leaves none behind. To-Do (`examples/todos`) has a spec that resizes the window, runs `(reload)` and expects the dumped size to be the resized one. The spec fixture app `tests/apps/windows` seeds a frame saved on a larger screen and expects the window to open inside the spec's `(screen-size W H)`.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `frame` and its default; that a saved frame wins over `startup`; that the size is still held to the limits and the content's fit; that two open windows cannot share a name; that a saved place on a screen no longer attached opens on one that is.
- `docs/windows.adoc` (how-to): "Title and size the window" gains the one prop.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): where the frame is kept in and out of a spec, and that windows are not restorable.
- `docs/specs.adoc`, "Steps" (reference): `(move-window X Y)`.
- Release notes: "`Ui.window`'s `frame: Remember(name)` reopens a window where the user left it."

## Examples

To-Do (`examples/todos`) takes this as a leaf change: its window remembers its frame, so a list the user has made narrow and parked at the side of the screen is there on the next launch. The new code is one field of the `Ui.window` call, with a comment that says the name is what the frame is saved under and must differ between an app's windows.

## Open questions

- An app may want the placement as data, to sync it or to restore a layout of several windows. I recommend waiting for that need before porting `on_placement_change`; it can sit beside `frame` without changing it.
- Full window state restoration (`NSWindowRestoration`, the windows macOS reopens after a restart) is left out. Which windows are open is app state in the store, and an app that wants it back saves it in local storage.

## References

- roc-native-windows: `docs/guide-desktop-integration.adoc` ("Restore the window's position and size"), `platform/Ui.roc:35-69`, `:106`, `host/src/surfaces.rs:1517`.
- https://developer.apple.com/documentation/appkit/nswindow/setframeautosavename(_:)
- https://developer.apple.com/documentation/appkit/nswindow/framedescriptor
- https://developer.apple.com/documentation/appkit/nswindow/setframe(from:)
- https://developer.apple.com/documentation/appkit/nswindow/isrestorable
- https://developer.apple.com/documentation/appkit/nswindow/constrainframerect(_:to:)
