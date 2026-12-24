---
title: Build menu bar apps that have no Dock icon
area: desktop
kind: feature
size: M
depends_on: ["Show a status item with a menu in the menu bar", "Hide a window without closing it, and show it again", "Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Develop inside an app bundle with `macos.roc dev --bundle`"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, platform/App.roc, platform/ServiceWire.roc, platform/main.roc, host/app/App.swift, host/app/Host.swift, host/effects/Effects.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift, tests/star/tool/, docs/tool.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/services.adoc, docs/ui.adoc, docs/desktop.adoc, docs/architecture.adoc, docs/index.adoc, docs/search-config.tsv, tests/apps/menubar]
---

An author can build a menu bar app with no Dock icon and no App Switcher entry, keeping a status item always visible, mounting its window `Hidden`, and placing a Quit command in its own menu. Today `Main.main` forces `.regular` activation policy (`host/app/App.swift`), `App.info_plist` cannot emit `LSUIElement` (`cli/App.roc`), and only the system application menu carries Quit.

## Proposed API

One new field in `macos.json`:

```json
{
  "name": "Menubar",
  "id": "com.example.menubar",
  "presence": "menu_bar"
}
```

`presence` accepts `"dock"` (default) or `"menu_bar"`, also exposed as `--presence` via `Meta.flag_field` (`cli/Meta.roc`). `Meta` decodes it at the door into `Presence : [Dock, MenuBar]`; any other non-empty string fails `Meta.check` (`BadField`) with a one-sentence explanation in `MacOS.explain`.

One exposed platform module `platform/App.roc` (already introduced by "Let a window hear its close request, and hold quit while work is unsaved") gives menu bar apps programmatic quit commands:

```roc
## Control the running application.
App := [].{

	## Request a normal quit, as Command-Q does. Any active `Engine.guard_leave`
	## holds the quit and delivers a close request to the window's close handler.
	quit : () -> Engine.Command

	## Terminate immediately, bypassing any active `Engine.guard_leave`
	## (used after the user chooses "Don't Save").
	quit_now : () -> Engine.Command

	## Cancel a held quit (`applicationShouldTerminate`), telling macOS not to
	## terminate (added in `windows/03`; no-op when no quit is pending).
	cancel_quit : () -> Engine.Command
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

Menu bar apps combine `presence: "menu_bar"`, `Ui.status_item`, and `Ui.window` with initial `visibility: Hidden` and a `close` handler that writes `Hidden`.

## Host work

`App.info_plist` (`cli/App.roc`) writes `<key>LSUIElement</key><true/>` when `meta.presence == MenuBar` and emits nothing for `Dock`, keeping existing plists byte-identical.

In `host/app/App.swift`, `Main.main` reads `Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true` and sets `NSApp.setActivationPolicy(.accessory)` when true or `.regular` otherwise. Under `ROC_SPEC`, a `(presence menu-bar)` setup directive sets `.accessory` before launch finishes; bare `dev` runs have no `Info.plist` and run as `.regular`, so menu bar apps develop inside a bundle with `macos.roc dev --bundle`.

`Menus.buildStandardBar` still builds and installs `NSApp.mainMenu` for `.accessory` menu bar apps (even though macOS hides the top menu bar while the app is an accessory), so standard Edit keyboard shortcuts (`⌘C`, `⌘V`, `⌘X`, `⌘A`, `⌘Z`) continue working inside menu-bar app windows and status-item popovers.

`App.cancel_quit` (`SERVICE_CMD` kind `231`, added in `windows/03`), `App.quit` (`SERVICE_CMD` kind `232`), and `App.quit_now` (`SERVICE_CMD` kind `233`) register in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.free`.

`App.quit` calls `NSApp.terminate(nil)` on `@MainActor` after the batch settles, passing through `applicationShouldTerminate(_:)`. Aligned with `windows/03` and `windows/08`, if `Engine.guard_leave` is active and a window has a `close-request` handler, `applicationShouldTerminate(_:)` sets `terminationPending = true`, returns `.terminateLater` (not `.terminateCancel`), and dispatches `close-request` to that window's handler even if the window is currently `Hidden` (`WindowHost` / `WindowKind`). A handler that needs to prompt the user writes `Visible` first; a handler that saves silently calls `App.quit_now()` afterwards; a handler that cancels calls `App.cancel_quit()` (`SERVICE_CMD` `231`), which clears `terminationPending` and calls `NSApp.reply(toApplicationShouldTerminate: false)`.

`App.quit_now` (`SERVICE_CMD` `233`) completes a pending termination by clearing `terminationPending` and calling `NSApp.reply(toApplicationShouldTerminate: true)` (winning over any earlier `App.quit` in the same batch); when no termination is pending, it sets `forceQuit = true` so `applicationShouldTerminate(_:)` returns `.terminateNow` and calls `NSApp.terminate(nil)`.

If after mount an `.accessory` app has zero `ui-status-item` nodes and zero visible windows, the host logs a one-line warning on stderr so headless invisible apps are diagnosed quickly.

No new `host/interfaces.json` symbol or user prompt is required.

## Modelling

Quint: extends `models/window_ownership.qnt` with activation policy and held quits over hidden windows.

- State added: `policy` (`Regular` or `Accessory`), extending the `terminationPending` (`.terminateLater`) quit state from `windows/03` and `windows/08`.
- Actions added: `appQuit`, `appQuitNow`, `cancelQuit` (`SERVICE_CMD` `231`), and `dispatchCloseRequest` permitted on hidden windows.
- Invariants: `invHeldQuitReachesHiddenWindow` (a `.terminateLater` held quit dispatches `close-request` even when `onScreen == false`), `invQuitNowNeverHeld` (completing `terminationPending` with `reply(true)` or forcing `.terminateNow`), `invTerminateReplyBalanced` (carried from `windows/03`), `invPolicyChangesNoLifetime` (regular and accessory policies share identical close/exit lifetimes), alongside `invNoDispatchAfterExit` and `invQuitHeldOnlyWithGuardAndHandler`.
- Witness runs: `quitFromStatusMenuWhileHiddenTest`, `guardedQuitShowsWindowAndAsksTest`, `quitNowUnderGuardTest`.

`host/tests/WindowOwnershipModelTests.swift` adds these actions and witnesses. Replay-only: all actions run on `@MainActor`.

roc-star: extends `tests/star/tool/`. `correctness.roc` verifies `presence` parses `"menu_bar"` -> `MenuBar`, `"dock"` or `""` -> `Dock`, and rejects any other non-empty text; and that `App.info_plist` emits `LSUIElement` iff `presence == MenuBar` (constant work, no `perf.roc` workload needed).

## Tests

`expect`s in `cli/Meta.roc` and `cli/App.roc` verify `"dock"`, `"menu_bar"`, `--presence`, invalid values, and exact `Info.plist` output.

`cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift` add `(presence menu-bar)`. In `tests/apps/menubar`, specs verify the window mounts hidden (`expect-window hidden`), "Show Window" in the status menu reveals it (`expect-window visible`), standard Edit shortcuts remain wired via `NSApp.mainMenu` in `.accessory` mode, closing it hides it while keeping the status item alive, Quit exits cleanly (`expect-exit`), and a guarded Quit brings the hidden window forward to ask.

## Documentation

- `docs/desktop.adoc`, "Build a menu bar app" (how-to): walk through the four pieces (`presence: "menu_bar"`, `Ui.status_item`, `visibility: Hidden` + `close`, and `App.quit`), referencing `tests/apps/menubar` and `macos.roc dev --bundle`.
- `docs/tool.adoc` ("`macos.json`") and `docs/specs.adoc` ("Setup"): document `presence` (`"dock"` / `"menu_bar"`) and `(presence menu-bar)`.
- `docs/services.adoc`, "App" (reference), and `platform/App.roc` doc comments: document `App.quit`, `App.quit_now`, and `App.cancel_quit` (`()` signature, `.terminateLater` guard behavior).
- `docs/ui.adoc` ("The window"): note `visibility: Hidden` + `presence: "menu_bar"` workflow.
- `docs/architecture.adoc` ("Boot and lifecycle"): document `LSUIElement` policy check and `SERVICE_CMD` quit handling.
- `docs/wire-numbers.adoc`: confirm `SERVICE_CMD` `231` (`App.cancel_quit`), `232` (`App.quit`), and `233` (`App.quit_now`).
- `docs/search-config.tsv`: ensure `App.quit`, `App.quit_now`, and `App.cancel_quit` are indexed.

Release notes: "`macos.json` takes `presence: \"menu_bar\"` for apps without a Dock icon."

## Examples

Covered by `tests/apps/menubar` (and `docs/desktop.adoc` includes its source). Stopwatch keeps its Dock icon, and its status menu adds Quit Stopwatch using `App.quit()`.

## Decisions

- **Keep `Menus.buildStandardBar` installing `NSApp.mainMenu` for `.accessory` apps**: Even though `.accessory` apps do not display an application menu bar, AppKit still routes `⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z` through `NSApp.mainMenu`, so building the standard menu bar keeps text editing shortcuts working inside menu-bar windows and popovers.
- **Name the `macos.json` key `presence` with `"dock"` and `"menu_bar"`**: `presence` describes user-visible app placement instead of exposing Apple's `LSUIElement` plist key.
- **Keep `App` for the app as a whole, with `quit`, `quit_now`, and `cancel_quit` (`() -> Engine.Command`)**: `App` groups `App.events` and the process-level commands without overloading `Ui`, `quit_now` avoids confusion with macOS's system Force Quit dialog, and `cancel_quit` (`SERVICE_CMD` `231`, added in `windows/03`) explicitly resolves a `.terminateLater` quit with `reply(toApplicationShouldTerminate: false)`.
- **Keep `--presence` CLI override via `Meta.flag_field`**: Leaving `Meta`'s flat-field rule uniform keeps CLI overrides predictable without special-case exceptions.
- **Defer runtime switching between Dock and accessory modes**: Changing activation policy live needs persisted user preferences and dynamic menu-bar rebuilding; a dedicated follow-up plan can add it if an app needs a "Show Dock icon" toggle.

## Performance

- **What can grow:** Turns while no window shows, and how long the app stays running, which is days. Memory and wakeups must not grow with the running time.
- **Record:** The `tests/apps/menubar` specs, and a long idle run of that fixture. Visibility and status item growth are recorded by their own scenarios, so this needs a `bench/app` scenario only for 1, 16 and 256 hide and show cycles from the status menu.
- **Expected cost:** An idle app with a mounted status item and a hidden window makes no turns, no syncs and no timer of the host's. Each quit command is 1 turn. Heap and views stay flat across the cycles.
- **Look for:** A layout or a drawing pass for the hidden window, a main menu rebuilt on each turn though it is never shown, and views or monitors left behind by each show.
- **Queries:** `turns`, `syncs`, `resources` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Meta.roc` and `cli/App.roc` parse `presence` (`Dock` / `MenuBar`), support `--presence`, reject invalid values via `MacOS.explain`, and emit `<key>LSUIElement</key><true/>` only for `MenuBar`.
- [ ] `platform/App.roc` exposes `quit : () -> Engine.Command`, `quit_now : () -> Engine.Command`, and `cancel_quit : () -> Engine.Command` (`SERVICE_CMD` `231`, `232`, `233`).
- [ ] `host/app/App.swift` and `host/effects/Effects.swift` set `.accessory` from `LSUIElement` (or spec `(presence menu-bar)`), still run `Menus.buildStandardBar` to install `NSApp.mainMenu` so standard Edit shortcuts (`⌘C`/`⌘V`/`⌘X`/`⌘A`/`⌘Z`) work inside `.accessory` windows and popovers, return `.terminateLater` (not `.terminateCancel`) on guarded `App.quit` while delivering `close-request` to hidden windows, complete pending terminations via `NSApp.reply(toApplicationShouldTerminate: true)` on `App.quit_now` (or set `forceQuit = true` and call `NSApp.terminate(nil)` when none is pending) and `reply(false)` on `App.cancel_quit`, and warn if an accessory app mounts neither status item nor visible window.
- [ ] `models/window_ownership.qnt` (extended invariants and 3 witnesses) and `host/tests/WindowOwnershipModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `cli/Meta.roc` / `cli/App.roc` `expect`s, `tests/star/tool/correctness.roc`, and `tests/apps/menubar` specs pass.
- [ ] `docs/desktop.adoc`, `docs/tool.adoc`, `docs/specs.adoc`, `docs/services.adoc`, `docs/ui.adoc`, `docs/architecture.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Tray.roc` (`quit`, `force_quit`).
- https://developer.apple.com/documentation/bundleresources/information-property-list/lsuielement
- https://developer.apple.com/documentation/appkit/nsapplication/activationpolicy-swift.enum
- https://developer.apple.com/documentation/appkit/nsapplication/terminate(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminate(_:)
