---
title: Open a window minimized, zoomed or full screen, and report its state
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, examples/starter, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/window_frame.qnt, tests/star/window, tests/apps/windows, cli/Bundle.roc, examples/mandelbrot]
---

An app can open its window minimized, zoomed or in full screen, and hear when the user changes that, for example to hide a sidebar in full screen. Today the host sets no collection behaviour on the window and never calls `zoom`, `miniaturize` or `toggleFullScreen` (`host/App.swift:24-28`; none of the three appears in `host/`). Its sizing pass also assumes a normal window: `sync` calls `setContentSize` whenever the content's fit differs from the window's size (`host/Views.swift:918-924`), which would fight a window that is zoomed or in full screen.

## Proposed API

```roc
## How a window is presented: at its own size, in the Dock, zoomed to
## its standard frame, or in a full-screen space.
WindowState : [Normal, Minimized, Zoomed, FullScreen]

WindowStartup := {
	# … position and size …
	state : WindowState ?? Normal,
}

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	on_state_change : [IgnoreState, Handle(HandlerOf(ctx, WindowState))] ?? IgnoreState,
}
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

The shape follows `WindowStartup.state` and `WindowMode` on Windows (roc-native-windows `platform/Ui.roc:33`, `:114`). `Maximized` is `Zoomed`, because zooming is the macOS operation and a zoomed window does not always fill the screen. One type serves both the starting state and the reported one, where Windows has two with the same four cases.

The app does not set the state after the window opens. The user has the title bar's buttons, and the standard View menu item for full screen arrives with the menu bar.

## Host work

A `Resizable` window gets `collectionBehavior` `.fullScreenPrimary`; a `FixedSize` one gets `.fullScreenNone`. That settles whether a window can go full screen for the View menu's Enter Full Screen item, which "Give every app the standard App, File, Edit, View, Window and Help menus" adds and which sends `toggleFullScreen(_:)` to the key window.

`startup-state` (`normal`, `minimized`, `zoomed`, `full-screen`) is applied once, after the window is first shown: `miniaturize(nil)`, `zoom(nil)` when `isZoomed` is false, or `toggleFullScreen(nil)`. A window that opens minimized is not made key.

`sync` must not resize the window while it is not normal. When the style mask holds `.fullScreen`, or `isZoomed` or `isMiniaturized` is true, the pass still lays out and still sets `contentMinSize`, but skips `setContentSize`. It fits again when the window returns to normal. In full screen and when zoomed, content smaller than the window fills it through the page's document, which already stretches to the clip view (`host/Host.swift:102-110`), and larger content scrolls.

A `FitContent` window with no scroll area or list has one right size. For it the delegate implements `windowWillUseStandardFrame(_:defaultFrame:)` and answers the frame of the content's fit, so the zoom button leaves it as it is. Any other window zooms to AppKit's default frame.

The window delegate reports changes through `windowDidEnterFullScreen`, `windowDidExitFullScreen`, `windowDidMiniaturize`, `windowDidDeminiaturize`, and `windowDidResize` (for a change in `isZoomed`). Each change dispatches `window-state` at the `ui-window` node with the text `normal`, `minimized`, `zoomed` or `full-screen`, one engine turn through `Host.send` on the main thread. When two hold at once the host reports one, in this order: minimized, full screen, zoomed. A zoomed window that is minimized reports `minimized`, and `zoomed` again when it is restored. The state `startup` asked for is reported too, once it has taken effect, so the app's cell never starts out wrong. `Ui.window` decodes the word at the door and crashes on one it does not know, naming `Ui.window`.

Entering full screen is animated and AppKit calls the delegate when it is done; the host sends the event from those callbacks and never guesses the state from a frame.

No new symbols are expected in `host/interfaces.json`: everything here is a message to `NSWindow` or a delegate method of the host's own.

This needs the per-window sizing state that "Add Ui.window to set a window's title, size limits and starting placement" asks for, and nothing more from the host's structure.

## Modelling

Quint. `models/window_frame.qnt` gains the window's presentation. The new state is three facts AppKit holds (minimized, zoomed, in full screen), a full-screen transition in flight, the state `startup` asked for, and the last state reported to Roc. The new actions are `applyStartupState`, `userZoom`, `userMiniaturize`, `userDeminiaturize`, `toggleFullScreen`, `windowDidEnterFullScreen`, `windowDidExitFullScreen` and `dispatchWindowState`, beside the `sync` the model already has. It checks:

- `invNoResizeWhileNotNormal`: `sync` sets the content size only in a normal window with no transition in flight;
- `invRefitOnReturnToNormal`: a window back in the normal state is fitted again before the next turn ends;
- `invReportedMatchesAtRest`: when no event is pending, the last reported state is the window's state;
- `invReportsOnlyChanges`: two reports in a row never carry the same state;
- `invStartupStateReportedOnce`: the state `startup` asked for is reported once, after it took effect.

The witness runs are `opensZoomedThenContentGrowsTest`, `fullScreenExitRefitsTest`, `zoomedThenMinimizedThenRestoredTest`, `zoomLeavesFitContentWindowTest` and `stateChangesDuringBatchTest`. `host/tests/WindowFrameModelTests.swift` gains the new actions and witness cases, feeding the delegate's callbacks to the real state tracking in the model's order. Replay only: every transition is on the main thread.

roc-star. `tests/star/window/correctness.roc` gains the state words: each of the four states decodes back from its word, and a generated string that is none of the four words decodes to an error that carries the string. `tests/star/window/perf.roc` gains the decoder over words of 1 to 4,096 bytes with `max_growth: Linear`, so a long unknown word costs no more than reading it once. Music's choice of layout from the state is one `match`, covered by an `expect` in its `logic/`.

## Tests

A spec's window is on a virtual screen and never takes focus (`host/Spec.swift:6-18`), so it must not enter a real full-screen space or the Dock. A new step `(set-window-state STATE)` simulates the change, as `(set-window-mode minimized)` does on Windows (roc-native-windows `docs/guide-desktop-integration.adoc:362`): the host records the state, sizes a `zoomed` or `full-screen` window to the virtual screen's room, and sends the event. `startup.state` in a spec goes through the same simulation. A dump's window line gains `:state zoomed` (or `minimized`, `full-screen`) when the state is not normal.

Music (`examples/starter`) has a spec that enters full screen and expects the panels gone and the visualizer at the screen's size, then leaves it and expects them back. Mandelbrot (`examples/mandelbrot`) has the same spec for its control strip. The spec fixture app `tests/apps/windows` covers each starting state and the zoom rule for a `FitContent` window.

`platform/Ui.roc` gets `expect`s for the state words in both directions.

## Documentation

- `docs/ui.adoc`, "The window" (reference): the starting state and its default; the event and when it fires; which state is reported when two hold at once; that a `FixedSize` window has no full screen; the zoom rule for a `FitContent` window; that an app does not set the state after the window opens.
- `docs/windows.adoc` (how-to): a new section, "Change the layout in full screen", that walks through keeping the reported state in a cell and choosing Music's layout from it.
- `docs/architecture-views.adoc`, "Layout" (explanation): when `sync` leaves the window's size alone, with a Mermaid state diagram of the four states and the delegate callbacks that move between them. "The vocabulary on the wire" (reference table): `startup-state` and `window-state`.
- `docs/specs.adoc`, "Steps" and "Dumps" (reference): `(set-window-state STATE)` and `:state`.
- Release notes: "A window can open minimized, zoomed or in full screen, and reports its state."

## Examples

Music (`examples/starter`) takes this. In full screen the player shows its visualizer and lyrics alone, edge to edge, and brings the queue, EQ and editor panels back when the user leaves full screen. The new code is one cell for the reported state and one `match` that picks the layout, with comments that say why the app follows the reported state and never guesses it from the window's size. `cli/Bundle.roc` is regenerated; see "Ask a question in a native alert with Ui.alert" for adopting the starter's three window changes together.

Mandelbrot (`examples/mandelbrot`) takes it too, once "Replace workers with Mandelbrot, a fractal explorer" has landed: in full screen the picture fills the screen and the control strip goes.

Both `README.md` files link to "Change the layout in full screen".

## Open questions

- Windows also has `visibility : Signal(ctx, [Visible, Hidden, Minimized])` for hiding to the tray. I recommend leaving it out here. Hiding a Mac app's last window needs a way back, which is the Dock icon's reopen event or a status item, and that belongs with the status item work.
- Whether the green button enters full screen or zooms by default is the user's and AppKit's choice once `.fullScreenPrimary` is set. I recommend not exposing a prop for it.

## References

- roc-native-windows: `platform/Ui.roc:27-33`, `:110-116`; `docs/ui.adoc` ("Windows and dialogs").
- https://developer.apple.com/documentation/appkit/nswindow/togglefullscreen(_:)
- https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/fullscreenprimary
- https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/fullscreen
- https://developer.apple.com/documentation/appkit/nswindow/zoom(_:)
- https://developer.apple.com/documentation/appkit/nswindow/iszoomed
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowwillusestandardframe(_:defaultframe:)
- https://developer.apple.com/documentation/appkit/nswindow/miniaturize(_:)
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidenterfullscreen(_:)
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidexitfullscreen(_:)
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowdidminiaturize(_:)
