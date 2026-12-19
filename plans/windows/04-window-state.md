---
title: Open a window minimized, zoomed or full screen, and report its state
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/App.swift, host/window/WindowHost.swift, host/window/Views.swift, host/core/TurnQueue.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/starter/, cli/Bundle.roc, examples/mandelbrot/, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/window_frame.qnt, host/tests/WindowFrameModelTests.swift, tests/star/window/, tests/apps/windows/]
---

An app can open its window minimized, zoomed, or in full screen, and hear when the user changes that state (for instance, to hide side panels in full screen). Today the host sets no collection behaviour on the window, never calls `zoom`, `miniaturize`, or `toggleFullScreen`, and `WindowHost.sync` calls `setContentSize` whenever content fit differs from the window's size, fighting zoomed or full-screen frames.

## Proposed API

```roc
## How a window is presented: normal size, minimized in the Dock, zoomed to
## its standard frame, or in a full-screen Space.
WindowState : [Normal, Minimized, Zoomed, FullScreen]

## Whether the app observes window state changes.
WindowStateChange(ctx) : [IgnoreState, Handle(HandlerOf(ctx, WindowState))]

WindowStartup := {
	# … position and size …
	state : WindowState ?? Normal,
}

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	on_state_change : WindowStateChange(ctx) ?? IgnoreState,
}

## Pure word codecs shared with `Ui.window` and `tests/star/window/`.
encode_window_state : WindowState -> Str
decode_window_state : Str -> Try(WindowState, [UnknownWindowState(Str)])
```

```roc
Ui.window(
	{
		startup: { state: Zoomed },
		on_state_change: Handle(Engine.handle(|state| [cells.presented.set(state)])),
	},
	content,
)
```

`WindowState` combines `WindowStartup.state` and `WindowMode` from `roc-native-windows`, replacing `Maximized` with `Zoomed`. The app reads state changes rather than mutating state after launch; the user drives transitions via title bar buttons or View > Enter Full Screen.

## Host work

- Collection behaviour: `Resizable` windows set `collectionBehavior` `.fullScreenPrimary`; `FixedSize` windows set `.fullScreenNone`, disabling View > Enter Full Screen (`toggleFullScreen(_:)`). Launching a `FixedSize` window with `startup.state == FullScreen` stops with `fatal` ("a FixedSize window cannot open in FullScreen").
- Startup state: `startup-state` (`normal`, `minimized`, `zoomed`, `full-screen`) applies once after the window is shown (`miniaturize(nil)` without making key, `zoom(nil)` when `!isZoomedState`, or `toggleFullScreen(nil)`).
- `sync` guard and explicit zoom tracking: AppKit defines `NSWindow.isZoomed` by comparing the current frame to `windowWillUseStandardFrame(_:defaultFrame:)`. For a `!flexible` `FitContent` window whose `windowWillUseStandardFrame` returns the content-fit frame, `window.isZoomed` is `true` even at resting size, which would misreport `Zoomed` and freeze `WindowHost.sync` forever. Therefore `WindowHost` never equates `window.isZoomed` with `WindowState.Zoomed` on `FitContent` windows: it tracks zoomed state explicitly (`isZoomedState`), keeping `!flexible` `FitContent` windows at `Normal` and toggling `isZoomedState` on resizable/flexible windows via `windowShouldZoom(_:toFrame:)`. Clear `isZoomedState` ONLY when `window.inLiveResize` is true or inside `windowDidEndLiveResize(_:)`, never on non-live programmatic or `zoom(_:)` animation `windowDidResize(_:)` callbacks (which would otherwise clear `isZoomedState` mid-animation). While `.fullScreen`, `isMiniaturized`, `isZoomedState`, or `fullScreenTransitionInFlight` (`windowWillEnterFullScreen`/`windowWillExitFullScreen` until `windowDidEnterFullScreen`/`windowDidExitFullScreen`) holds, `WindowHost.sync` still lays out views and updates `contentMinSize` but skips `setContentSize`. Once back to `Normal` with no transition in flight, `sync` refits the window. In full screen and zoomed modes, `document` stretches to fill `page.contentView` when smaller and scrolls when larger.
- `windowWillUseStandardFrame(_:defaultFrame:)`: for a `FitContent` window with no scroll area or list (`!flexible`), returns the content-fit frame so zoom leaves it sized to its content (while explicit zoom tracking keeps its reported state at `Normal`); all other windows zoom to AppKit's default frame.
- Display link pausing on miniaturize and occlusion: aligned with `desktop/09`, `windowDidMiniaturize(_:)`, `windowDidDeminiaturize(_:)`, and `windowDidChangeOcclusionState(_:)` forward to all `DrawingSurface` views owned by that `WindowHost` to re-evaluate ticking: ticking requires `window.isVisible && !window.isMiniaturized` in all modes, and gates `window.occlusionState.contains(.visible)` on `!Host.scripted && !Settings.current.driven` so occluded interactive runs stop burning frames while headless macOS CI and scripted `(frame-clock display)` / `ROC_AV_TIMING=1` specs keep ticking.
- State derivation and deduplication: window delegate callbacks (`windowDidEnterFullScreen`, `windowDidExitFullScreen`, `windowDidMiniaturize`, `windowDidDeminiaturize`, `windowShouldZoom`, `windowDidResize` when `window.inLiveResize`, `windowDidEndLiveResize`) compute `WindowState` on `@MainActor` from explicit `isZoomedState` with precedence `Minimized > FullScreen > Zoomed > Normal` (a zoomed window that is minimized reports `Minimized`, then `Zoomed` when restored). Changes dispatch `window-state` (`normal`, `minimized`, `zoomed`, `full-screen`) through `Host.send` (entering `TurnQueue` if `applying` is true) only when the derived state differs from `lastReportedState` (reset on `reload()`). `Ui.window` decodes via `decode_window_state` and calls `crash "Ui.window: ..."` on an unknown word.

Everything runs on `@MainActor`. No new symbols join `host/interfaces.json`.

## Modelling

Quint: `models/window_frame.qnt` (`module window_frame_rules` + `module window_frame`, replay only on `@MainActor`) adds window presentation state.

- State added: `minimized`, `zoomed`, `fullScreen`, `fullScreenTransitionInFlight`, `startupState`, and `lastReportedState`.
- Actions added (`step = any { nondet ... }` for `--mbt`): `applyStartupState`, `userZoom`, `userMiniaturize`, `userDeminiaturize`, `toggleFullScreen`, `windowDidEnterFullScreen`, `windowDidExitFullScreen`, `dispatchWindowState`.
- Invariants (`allInvariants`):
  - `invNoResizeWhileNotNormal`: `sync` calls `setContentSize` only when `Normal` and not transitioning.
  - `invRefitOnReturnToNormal`: returning to `Normal` refits before the next turn ends.
  - `invReportedMatchesAtRest`: when no event is pending, `lastReportedState` matches the derived window state.
  - `invReportsOnlyChanges`: two consecutive reports never carry the same `WindowState`.
  - `invStartupStateReportedOnce`: the requested startup state is reported once after taking effect.
- Witnesses: `opensZoomedThenContentGrowsTest`, `fullScreenExitRefitsTest`, `zoomedThenMinimizedThenRestoredTest`, `zoomLeavesFitContentWindowTest` (confirming `!flexible` `FitContent` stays `Normal` and `sync` continues resizing as content grows), `stateChangesDuringBatchTest`.
- Host test: `host/tests/WindowFrameModelTests.swift` replays generated traces and all five witnesses against `WindowHost` state tracking, verifies a `!flexible` `FitContent` window stays `Normal` and refits even when `NSWindow.isZoomed` would read `true`, verifies `isZoomedState` is cleared only when `window.inLiveResize` is true or in `windowDidEndLiveResize(_:)` (not on non-live or `zoom(_:)` animation `windowDidResize(_:)` callbacks), and verifies `DrawingSurface` display links pause on miniaturize / non-visible occlusion (with `occlusionState.contains(.visible)` gated on `!Host.scripted && !Settings.current.driven`) and resume on deminiaturize / visible occlusion.

roc-star: `tests/star/window/correctness.roc` verifies `decode_window_state(encode_window_state(s)) == Ok(s)` for all four tags and confirms arbitrary non-matching strings return `Err(UnknownWindowState(s))` without crashing. `tests/star/window/perf.roc` checks `decode_window_state` over 1 to 4,096 byte strings with `max_growth: Linear`. Music's layout selection in `logic/` is covered by `expect`s.

## Tests

In spec mode (`Settings.current.screen == .virtual`, `host/driver/Spec.swift`), windows never enter a real Space or Dock. `(set-window-state STATE)` (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`) simulates the state change, sizes `zoomed` or `full-screen` windows to `SpecScreen.room`, and dispatches `window-state`; `startup.state` uses the same path. `Host.dumpWindow()` (`host/driver/Dump.swift`) prints `:state zoomed` (`minimized`, `full-screen`) when not `Normal`.

- Music (`examples/starter`) enters full screen, verifies panels hidden and visualizer sized to screen, then exits and verifies panels return.
- Mandelbrot (`examples/mandelbrot`) enters full screen and verifies its control strip hides.
- `tests/apps/windows` tests each starting state, `FixedSize` + `FullScreen` `fatal`, and `FitContent` zoom behavior.
- `platform/UiWords.roc` and `platform/Ui.roc` add `##`-documented happy and negative `expect`s for `encode_window_state` / `decode_window_state`.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `WindowState`, `WindowStateChange`, `startup.state`, `on_state_change`, precedence (`Minimized > FullScreen > Zoomed > Normal`), `FixedSize` restriction, `FitContent` zoom rule, and why apps do not mutate state after open. Add `WindowState` and `WindowStateChange` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Change the layout in full screen", walking through Music's layout `match`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (`startup-state`, `window-state`) and "Layout" (Mermaid state diagram of the four states and delegate callbacks, explicit zoom tracking vs `NSWindow.isZoomed` on `FitContent` windows, and display-link pausing on miniaturize/occlusion).
- `docs/specs.adoc`, "Steps" and "Dumps": `(set-window-state STATE)` and `:state`.
- Release notes: "A window can open minimized, zoomed or in full screen, and reports its state."

## Examples

Music (`examples/starter`) stores `presented : WindowState` and switches between its full UI and edge-to-edge visualizer/lyrics in full screen, with comments explaining why layout reads the reported state rather than window dimensions (`cli/Bundle.roc` regenerated). Mandelbrot (`examples/mandelbrot`, after "Replace workers with Mandelbrot, a fractal explorer") hides its control strip in full screen. Both `README.md` files link to "Change the layout in full screen".

## Decisions

Window-hiding `visibility` stays out of `WindowState` because hiding an app's last window requires Dock reopen / status item recovery (`desktop/09`). With `.fullScreenPrimary`, whether the green button enters full screen or zooms stays under AppKit and user System Settings control rather than a platform prop. Zoomed state is tracked explicitly on `WindowHost` instead of reading `NSWindow.isZoomed`, because AppKit reports `isZoomed == true` at resting size whenever `windowWillUseStandardFrame` returns the content-fit frame for a `!flexible` `FitContent` window, which would misreport `Zoomed` and freeze `sync`; `isZoomedState` clears only when `window.inLiveResize` is true or inside `windowDidEndLiveResize(_:)` so non-live programmatic or `zoom(_:)` animation `windowDidResize(_:)` callbacks never clear it mid-animation. `DrawingSurface` display links pause on miniaturize and (when `!Host.scripted && !Settings.current.driven`, matching `desktop/09`) non-visible occlusion, resuming when visibility returns so hidden windows do not burn frames while headless CI specs keep ticking.

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` define `WindowState`, `WindowStateChange`, `WindowStartup.state`, `WindowProps.on_state_change`, `encode_window_state`, and `decode_window_state` with `##`-documented happy and negative `expect`s.
- [ ] `WindowHost` sets `.fullScreenPrimary`/`.fullScreenNone`, stops `fatal` if `FixedSize` starts `FullScreen`, applies `startup.state` once, tracks zoomed state explicitly (keeping `!flexible` `FitContent` windows at `Normal` instead of equating `NSWindow.isZoomed` with `WindowState.Zoomed`, and clearing `isZoomedState` only when `window.inLiveResize` is true or inside `windowDidEndLiveResize(_:)`, never on non-live or `zoom(_:)` animation `windowDidResize(_:)` callbacks), skips `setContentSize` when `Minimized`/`Zoomed`/`FullScreen`/transitioning, implements `windowWillUseStandardFrame`, forwards `windowDidMiniaturize`/`windowDidDeminiaturize`/`windowDidChangeOcclusionState` to `DrawingSurface` display-link ticking (gating `occlusionState.contains(.visible)` on `!Host.scripted && !Settings.current.driven` to match `desktop/09`), and dispatches deduplicated `Minimized > FullScreen > Zoomed > Normal` transitions through `TurnQueue`.
- [ ] `models/window_frame.qnt` passes `quint test` and `quint run --mbt` (all presentation invariants and 5 witnesses); `host/tests/WindowFrameModelTests.swift` passes trace replay, witnesses, `FitContent` zoom-trap checks, display-link pause/resume checks, and seeded walk under plain, ASan, and TSan builds.
- [ ] `tests/star/window/{correctness,perf}.roc` (`Linear` state decoder), `(set-window-state ...)`, `:state` dumps, Music, Mandelbrot, and `tests/apps/windows` specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, and `cli/Bundle.roc` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `platform/Ui.roc`, `docs/ui.adoc` ("Windows and dialogs").
- `NSWindow`: https://developer.apple.com/documentation/appkit/nswindow/togglefullscreen(_:), `fullscreenprimary`, `zoom(_:)`, `miniaturize(_:)`, `occlusionstate`.
- `NSWindowDelegate`: `windowWillUseStandardFrame(_:defaultFrame:)`, `windowShouldZoom(_:toFrame:)`, `windowDidEndLiveResize(_:)`, `windowDidEnterFullScreen(_:)`, `windowDidExitFullScreen(_:)`, `windowDidMiniaturize(_:)`, `windowDidDeminiaturize(_:)`, `windowDidChangeOcclusionState(_:)`.
