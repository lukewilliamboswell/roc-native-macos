---
title: Remember a window's frame between launches
area: windows
kind: feature
size: S
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/App.swift, host/window/WindowHost.swift, host/window/Views.swift, host/app/Boot.swift, host/core/Settings.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/todos/, docs/ui.adoc, docs/windows.adoc, docs/specs.adoc, docs/architecture.adoc, docs/search-config.tsv, models/window_frame.qnt, host/tests/WindowFrameModelTests.swift, tests/star/window/, tests/apps/windows/]
---

A window can reopen where the user left it, at the size they left it, with one prop and no storage code in the app. Today windows open centred at content fit on every launch (`host/app/App.swift`) with no frame autosave name or saved frame descriptor.

## Proposed API

```roc
## Whether a window remembers its frame across launches.
WindowFrame : [Forget, Remember(Str)]

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	frame : WindowFrame ?? Forget,
}

## Pure codec for `frame-name`: rejects empty names and NUL bytes.
encode_frame_name : WindowFrame -> Try([Absent, Name(Str)], [EmptyFrameName, InvalidFrameNameCharacter])
```

```roc
Ui.window({ frame: Remember("main") }, content)
```

`Remember(name)` saves the window's frame whenever moved or resized and restores it at launch before `startup.position` and `startup.size`. Two simultaneously open windows must not share a name. Unlike `roc-native-windows`, where `on_placement_change` pushes placement serialization into app code, AppKit persists named frames directly in `UserDefaults` (and `LocalStorage` in spec runs). `WindowPlacement`, `decode_window_placement`, and `on_placement_change` are omitted.

## Host work

`Ui.window` calls `encode_frame_name` (crashing with `"Ui.window: ..."` on empty names or NUL bytes) and sends `frame-name` when `Remember(name)` is active. `frame-name` is read once when `ui-window` mounts; an empty name or a name already held by another open `WindowHost` is a `fatal` error naming `frame`. On `Host.retire()` (`reload()`) or unmount, the host calls `oldWindow.setFrameAutosaveName("")` before closing `oldWindow` and before creating any replacement window, and releases its active name claim so neither `Host` nor AppKit's process-wide autosave table collides on reload.

- Live runs (`Settings.current.storage == .standard`): before showing the window, the host calls `let restored = window.setFrameUsingName(name)` first and only then attaches `window.setFrameAutosaveName(name)`. When `restored` is `true`, the host sets `restoredFromSavedFrame = true` on `WindowHost` so initial `startup.position`/`startup.size` placement is skipped and initial `FitContent` `sync` does not overwrite the user's restored frame; `sync` still preserves position, enforces `min_size` and `max_size`, and clamps the restored frame into the `visibleFrame` of the nearest attached `NSScreen` so frames saved on disconnected displays still open on screen. AppKit then persists subsequent moves and resizes automatically via `UserDefaults.standard`. Note `UserDefaults.standard` domain behavior in unbundled runs: a bundled `.app` isolates frames under its `CFBundleIdentifier`, whereas an unbundled run (`roc main.roc` or bare binary) stores under the executable's process-name domain.
- Spec runs (`Settings.current.storage == .ephemeral` or `.suite(...)`): never read or write `UserDefaults.standard` (`invDrivenRunNeverWritesDefaults`). Instead, store `window.frameDescriptor` in `LocalStorage` under the internal key `"__roc_window_frame__:" + name`, restore it via `window.setFrame(from:)` clamped to `SpecScreen.room`, and set `restoredFromSavedFrame = true` when a saved descriptor was restored so initial `startup` and `FitContent` `sync` do not clobber it.
- State interaction: restore the remembered frame before applying `startup.state` (`Zoomed`/`FullScreen`) so exiting full screen returns to the remembered normal frame.
- Restoration opt-out: set `window.isRestorable = false` on all host windows so macOS state restoration never looks for an `NSWindowRestoration` class.

Everything runs on `@MainActor`. No new symbols join `host/interfaces.json`.

## Modelling

Quint: `models/window_frame.qnt` (`module window_frame_rules` + `module window_frame`, replay only on `@MainActor`) extends the frame model with saved frames.

- State added: `savedFrames` map by name, `restoredFromSavedFrame` flag, `attachedScreens`, `driven`, and `defaultsWrites` counter.
- Actions added (`step = any { nondet ... }` for `--mbt`): `restoreFrame` (at mount before `startup`, setting `restoredFromSavedFrame` when found), `saveFrame` (on move/resize), `detachScreen`, and `reload` (clearing `oldWindow.setFrameAutosaveName("")` before constructing the new window).
- Invariants (`allInvariants`):
  - `invRestoredFrameOnScreen`: every restored window sits inside the `visibleFrame` of an attached screen.
  - `invRestoredSizeWithinLimits`: a restored size passes through the same limit clamping as user resize.
  - `invSavedFrameWinsOverStartup`: `startup.position`, `startup.size`, and initial `FitContent` sizing apply only when `restoredFromSavedFrame` is false.
  - `invOneWindowPerName`: two simultaneously open windows never hold the same frame name.
  - `invDrivenRunNeverWritesDefaults`: a driven run reads and writes only spec storage, leaving `defaultsWrites == 0`.
- Witnesses: `firstLaunchUsesStartupTest`, `secondLaunchRestoresTest`, `savedOnDetachedScreenOpensOnScreenTest`, `savedSmallerThanContentGrowsTest`, `reloadRestoresTest`.
- Host test: `host/tests/WindowFrameModelTests.swift` replays generated traces and all five witnesses against the restore/clamping logic using frame descriptor strings, and verifies that `setFrameUsingName` runs before `setFrameAutosaveName`, `restoredFromSavedFrame = true` prevents initial `FitContent` `sync` from clobbering the saved frame, and `oldWindow.setFrameAutosaveName("")` avoids reload collisions.

roc-star: `tests/star/window/correctness.roc` verifies `encode_frame_name`: `Forget` produces `Absent`, non-empty valid names produce `Name(name)`, and `""` or strings containing `\0` return `Err(...)`. `tests/star/window/perf.roc` measures `encode_frame_name` over 64 to 65,536 byte names with `max_growth: Linear`.

## Tests

- `(move-window X Y)` (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`, `host/driver/Spec.swift`) moves the window as a user drag does; `(window-size W H)` (`docs/specs.adoc`, "Drawing surfaces and audio") resizes it. Both persist the frame descriptor when `Remember(name)` is active.
- To-Do (`examples/todos`): resizes the window, runs `(reload)`, and expects the dumped size to equal the resized size.
- `tests/apps/windows`: seeds a frame saved on a larger screen in `LocalStorage` and expects the window to clamp inside `(screen-size W H)`, plus tests `fatal` on empty/duplicate frame names.
- `platform/UiWords.roc`: `##`-documented happy and negative `expect`s for `encode_frame_name`.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `WindowFrame`, `frame` default, saved-frame precedence over `startup` and initial `FitContent` sizing, limit clamping, unique active name rule, off-screen recovery, and `UserDefaults.standard` domain behavior in bundled vs unbundled runs. Add `WindowFrame` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): "Title and size the window" adds `frame: Remember(...)`.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): `setFrameUsingName` before `setFrameAutosaveName`, `restoredFromSavedFrame`, clearing `setFrameAutosaveName("")` on unmount/reload, frame persistence in live (bundled vs unbundled `UserDefaults.standard` domain) vs spec runs, and `isRestorable = false`.
- `docs/specs.adoc`, "Steps" (reference): `(move-window X Y)`.
- Release notes: "`Ui.window`'s `frame: Remember(name)` reopens a window where the user left it."

## Examples

To-Do (`examples/todos`) sets `frame: Remember("main")` on its `Ui.window`, with a comment explaining that the name keys saved geometry and must be distinct across simultaneously open windows.

## Decisions

`on_placement_change` is deferred until an app needs placement data in Roc; it can sit beside `frame` later without breaking callers. `isRestorable = false` remains set on host windows because apps keep which windows are open in their own `Store` and local storage rather than `NSWindowRestoration`. Calling `setFrameUsingName(name)` before `setFrameAutosaveName(name)` lets the host inspect the `Bool` return value and set `restoredFromSavedFrame = true` so initial `startup` placement and `FitContent` `sync` never clobber the restored geometry; clearing `oldWindow.setFrameAutosaveName("")` on unmount and `reload()` before constructing the replacement window prevents AppKit's autosave table from colliding with itself.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `WindowFrame`, `WindowProps.frame`, and `encode_frame_name` with `##`-documented happy and negative `expect`s.
- [ ] Host calls `oldWindow.setFrameAutosaveName("")` on unmount/`reload()` before creating a new window, calls `setFrameUsingName(name)` before `setFrameAutosaveName(name)` in live runs (and restores `frameDescriptor` from spec `LocalStorage` under `"__roc_window_frame__:"` when driven), sets `restoredFromSavedFrame = true` so initial `startup` placement and `FitContent` `sync` do not overwrite the saved frame, sets `isRestorable = false`, enforces `min_size`/`max_size`/nearest-screen clamping, stops `fatal` on empty or duplicate active names, and documents `UserDefaults.standard` domain behavior in unbundled runs.
- [ ] `models/window_frame.qnt` passes `quint test` and `quint run --mbt` (all frame-restore invariants and 5 witnesses); `host/tests/WindowFrameModelTests.swift` passes trace replay, witnesses, `restoredFromSavedFrame`/reload-collision checks, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/window/{correctness,perf}.roc` (`Linear`), `(move-window X Y)`, To-Do reload spec, and `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture.adoc`, `docs/specs.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `docs/guide-desktop-integration.adoc` ("Restore the window's position and size"), `platform/Ui.roc`, `host/src/surfaces.rs`.
- `NSWindow`: `setFrameUsingName(_:)`, `setFrameAutosaveName(_:)`, `frameDescriptor`, `setFrame(from:)`, `isRestorable`, `constrainFrameRect(_:to:)`: https://developer.apple.com/documentation/appkit/nswindow
