---
title: Deliver the URLs and files macOS asks an app to open
area: desktop
kind: feature
size: M
depends_on: ["Declare URL schemes and document types in `macos.json`", "Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [platform/Launch.roc, platform/main.roc, host/app/App.swift, host/app/Host.swift, host/effects/Launch.swift, host/effects/Effects.swift, host/effects/Files.swift, host/driver/Simulated.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, models/pending_events.qnt, host/tests/PendingEventsModelTests.swift, tests/star/launch/, examples/todos, examples/checksum]
---

An app learns when macOS asks it to open a `roc-todos://task/42` link, double-clicked or Dock-dropped files, or a Dock icon click while running. Today `AppDelegate` implements neither `application(_:open:)` nor `applicationShouldHandleReopen(_:hasVisibleWindows:)` (`host/app/App.swift`), so macOS launches the app and drops the request, while boot facts always pass location `/` (`host/app/Boot.swift`).

## Proposed API

```roc
## What macOS asked the app to open, at launch or while running.
Launch := [].{

	## Whether the app has any non-hidden window on screen or in the Dock.
	WindowPresence : [Visible, NoneVisible]

	## - `UrlOpened(url)`: a link matching one of the bundle's URL schemes,
	##   at most 4,096 UTF-8 bytes (longer URLs are dropped).
	## - `FilesOpened(received)`: regular files the user opened with the app,
	##   as handles (`Grants.files` required to mint handles); `refused`
	##   counts files past the app's free handle slots.
	## - `Reopened(windows)`: the user activated the running app from Finder
	##   or the Dock.
	Event : [
		UrlOpened(Str),
		FilesOpened(Engine.Received),
		Reopened(WindowPresence),
	]

	## Deliver every buffered and subsequent open event in arrival order while
	## the asking site is mounted. Cold-launch requests arrive first.
	events : () -> Engine.Ask(Event, [Refused])
}
```

```roc
Engine.watch(
	Engine.const({}),
	|_| [Launch.events()],
	Engine.react(|_, result| match result {
		Ok(UrlOpened(url)) => follow_link(url)
		Ok(FilesOpened({ files, refused })) => inspect_files(files, refused)
		Ok(Reopened(_)) => [cells.window.set(Visible)]
		Err(Refused) => []
	}),
)
```

This replaces Windows' `SingleInstance` without `Grants.single_instance` or `app_id`. macOS launches a single process per user by default and routes subsequent Finder/Dock activations to the running instance, so no mutex or `WM_COPYDATA` forwarding is required. Unlike Windows, cold-launch URLs and files do not duplicate into `Boot` facts (`Engine.boot_url` / `boot.launch_files`): both cold and warm launches arrive through the same AppKit delegate callback, so buffering into `Launch.events` gives apps a single code path.

## Host work

`AppDelegate` implements `application(_:open:)` and `applicationShouldHandleReopen(_:hasVisibleWindows:)` on `@MainActor`. Because AppKit may call `application(_:open:)` during launch before `Host` mounts (`host/app/App.swift`), `AppDelegate` holds a `PendingEvents<PendingOpen>` value type (`host/effects/Launch.swift`, AppKit-free so host tests drive it directly) with a hard cap of 16 queued items. When full, the newest incoming event is dropped with a one-line stderr warning. The queue stores raw `URL` values rather than open file descriptors or handles, so dropped or unsubscribed cold-launch events leak zero handles or descriptors.

`Launch.events` registers in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.free` as a streaming `SERVICE_FX` (`32`) subscription (`kind` `224`, `Host.answer` tag `256` with `terminal = 0` for each event frame). Note that `Launch.events` itself does not require `Grants.files` so URL-only and `Reopened` apps work without file access; instead, `FilesOpened` checks `Grants.has(.files)` at delivery time (`invNoHandleWithoutGrant`). If `Grants.files` is absent, zero handles are minted and the file delivery is dropped with a stderr diagnostic naming `Grants.files`.

When `Launch.events` subscribes, `PendingEvents` drains buffered items FIFO, one `@MainActor` turn per event through `TurnQueue`, and an event whose files are still opening holds back those behind it, then delivers subsequent requests immediately as they arrive.

For custom URLs (`!url.isFileURL`), the host validates UTF-8 byte count `<= 4,096` and parses via `URLComponents`. It checks the lowercased scheme against `Bundle.main.infoDictionary["CFBundleURLTypes"]` (case-insensitive per RFC 3986). Unrecognized schemes, malformed URLs, or oversized URLs are dropped with a stderr log and never reach Roc. Payload: subtype `1` (`UrlOpened`) + `url:str`.

For file URLs (`url.isFileURL`), the host checks `Grants.has(.files)`, hands the URLs to the opening path that "Hold files by descriptor and raise the handle cap to 4096" gives every delivery: `realpath`, `open` and `fstat` run on a host queue, which skips directories and unreadable paths, and the main actor gets all the entries in one ordered answer. It then mints up to `pageHandles.free` handles (putting overflow in `refused`), and sends subtype `2` (`FilesOpened`) + `refused:u32` + handle list + file records. If all passed URLs are directories or unreadable, no empty event is sent.

For Dock reopen clicks, `applicationShouldHandleReopen(_:hasVisibleWindows:)` queries `hasVisibleWindows` (matching visible `WindowHost` windows) and queues `Reopened(.Visible)` or `Reopened(.NoneVisible)` (subtype `3`). It does **not** unconditionally return `false`:

- Return `true` when any non-hidden (`visibility == Visible`) `WindowHost` window has `isMiniaturized == true`, so clicking the Dock icon un-minimizes it as macOS users expect.
- Return `true` when no `Launch.events` subscriber is mounted and no host window is intentionally `visibility: Hidden`, preserving default AppKit reopen behavior for apps that never subscribe to `Launch.events`.
- Return `false` otherwise (no miniaturized non-hidden window, and either a `Launch.events` subscriber is mounted or a window is intentionally `visibility: Hidden`), so AppKit does not auto-create or reveal hidden windows behind the app's `visibility` signal.

On `AppDelegate.reload()`, `PendingEvents.reload()` bumps the generation and drops any prior subscription ID so the new engine receives only events arriving after reload (never replaying cold-launch events). On `teardownEffects` or subscription `CANCEL`, `PendingEvents` detaches the subscription cleanly.

No new `host/interfaces.json` symbols are needed (both methods are `NSApplicationDelegate` implementations). Bare `dev` runs and specs have no `Info.plist` scheme list; specs simulate requests directly, and developers test real Finder/URL routing with `macos.roc dev --bundle`.

## Modelling

Quint: `models/pending_events.qnt` models `PendingEvents` between system arrivals and the active subscription. ("Deliver notification clicks and action buttons to the app" and "Record opened files in the system's recent documents" share this type and model.)

- State: `phase` (`Launching`, `Running`, `TornDown`), `queue` (sequence of at most 16 items), `sub` (optional `(subId, generation)`), `delivered` (sequence of `(event, generation)`), `dropped` count, `minted` handles.
- Actions matching `PendingEvents` transitions: `arrive(event)`, `finishLaunching`, `subscribe`, `openFiles`, `filesOpened`, `deliverNext`, `cancel`, `reload`, and `teardown`.
- Invariants: `invBoundedQueue` (`queue.length() <= 16`), `invFifoNoDuplicates`, `invNoDeliveryToCancelledOrOldGen`, `invQueueDrainsWhenSubscribed`, `invHandlesMintedOnlyOnDelivery`, and `invNoHandleWithoutGrant` (when `hasFilesGrant == false`, `minted == 0`).
- Witness runs: `launchUrlTest` (pre-launch URL delivered first on subscribe), `overflowTest` (17 queued items drop the 17th), `reloadTest` (post-reload arrival goes only to new generation), `cancelThenArriveTest`.

`host/tests/PendingEventsModelTests.swift` replays Quint-generated traces, restates the witnesses, and runs a seeded walk. Replay-only: AppKit calls both delegate methods on `@MainActor`.

roc-star: new family `tests/star/launch/` over `Launch`. `correctness.roc` checks that `Event` wire encoding/decoding round-trips `UrlOpened`, `FilesOpened`, and `Reopened`, rejects URLs > 4,096 bytes (`UrlOpened` never decodes past 4,096), validates UTF-8 via `Str.from_utf8`, and keeps the decoder total over arbitrary bytes. `perf.roc` checks `max_growth: Linear` in URL length (up to 4,096 bytes) and file count (up to 256 files).

`examples/todos` adds `logic/Link.roc` (opaque `TaskId` / explicit error union `[UnknownScheme, MalformedPath, BadTaskId]`) and `examples/todos/tests/star/{correctness,perf}.roc`: `Link.parse(Link.to_str(id)) == Ok(id)` for all valid IDs, total refusal on arbitrary text, and `max_growth: Linear` in URL byte length.

## Tests

Spec setup and step additions in `cli/{Spec,SpecRun}.roc` (copied to `scripts/src/`), `host/driver/Spec.swift`, and `host/driver/Simulated.swift` all feed directly into `PendingEvents`:

- Setup: `(launch-url "roc-todos://task/42")` and `(launch-file "tests/fixtures/a.csv")` queue cold-launch requests before mount.
- Steps: `(open-url "...")`, `(open-files "path" ...)` (and `:scratch` support if needed), and `(reopen)` deliver requests to the running app.

Specs cover cold-launch URL, warm URL, cold-launch file + warm file, handle-cap overflow (`refused > 0`), missing `Grants.files` refusing file handle minting, `(reopen)` bringing a hidden window back, and host unit tests verify `applicationShouldHandleReopen` returns `true` for miniaturized non-hidden windows and for unsubscribed non-hidden apps while returning `false` for intentionally hidden windows.

## Documentation

- `docs/desktop.adoc`, "Open files and links from Finder" (how-to): declare `url_schemes` / `document_types` in `macos.json`, subscribe with `Launch.events`, and handle `UrlOpened`, `FilesOpened`, and `Reopened` using Checksum and To-Do as code. Notes `macos.roc dev --bundle` and Finder registration.
- `docs/services.adoc`, "Launch" (reference), and `platform/Launch.roc` doc comments: document `Event`, `WindowPresence`, cold-launch buffering, 16-event queue cap, 4,096-byte URL limit, regular-file filtering, and `Grants.files` requirement for `FilesOpened`.
- `docs/ui.adoc` ("Environment at launch"): point to `Launch.events` for launch URLs and files.
- `docs/specs.adoc`, "Setup" and "Steps": document the five launch lines.
- `docs/architecture-services.adoc`, "Launch" (explanation): delegate timing, `PendingEvents`, why handles mint at delivery, and Mermaid sequence diagram of cold-launch buffering.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `224` and answer tag `256`.
- `docs/search-config.tsv`: add `Launch.events`.

Release notes: "New module `Launch`: handle URLs and files opened by macOS and Dock reopen clicks."

## Examples

- Checksum (`examples/checksum`): routes `FilesOpened` into the same `logic/` verification path used by `Ui.file_button` and `Ui.drop_zone`, handling cold-launch "Open With" and Dock drops.
- To-Do (`examples/todos`): parses `roc-todos://task/<id>` via `logic/Link.roc` to select the task, or shows an inline note if the task ID does not exist.

Stopwatch adopts `Reopened` once "Hide a window without closing it, and show it again" lands. Each example's `README.md` adds a link to the how-to.

## Decisions

- **Deliver cold and warm opens through one `Launch.events` subscription**: Buffering pre-mount AppKit `open:` calls in `PendingEvents` avoids duplicating launch facts in `Boot` (`boot_url` / `launch_files`) and gives apps one code path.
- **Keep `Launch.events` as a `SERVICE_FX` subscription**: Using a service subscription aligns with Windows `SingleInstance.activations` and needs no engine root-ingress changes.
- **Allow multiple instances via `open -n` or direct binary launch**: macOS handles single-instance activation natively for `.app` launches; blocking explicit `open -n` launches fights user intent.
- **Return `true` from `applicationShouldHandleReopen` for miniaturized non-hidden windows and unsubscribed non-hidden apps**: Returning `false` unconditionally breaks standard Dock un-minimize and default reopen behavior in apps without a `Launch.events` subscriber. Returning `false` only when no non-hidden window is miniaturized and either a subscriber is mounted or a window is intentionally `Hidden` keeps both Dock un-minimize and `WindowProps.visibility` intact.
- **Keep `macos.roc run` spawning `Contents/MacOS/<name>` directly**: Direct execution preserves inherited stdio and exit codes; authors testing LaunchServices URL routing use Finder or `open` once to register the bundle.

## Performance

- **What can grow:** Files in one open request, the length of a URL and requests queued before mount. A delivery must not depend on what the app already shows.
- **Record:** The launch specs of To-Do and Checksum, and a scenario in `bench/app` that opens 1, 32 and 256 files. The roc-star `tests/star/launch` workloads keep linear growth.
- **Expected cost:** 1 turn for each event, at most 16 queued, and nothing while no event arrives: no timer. No file is opened on the main thread. Payload bytes and allocations grow linearly with the files, and no file past the free handle slots is opened.
- **Look for:** One turn or one hop for each file instead of one for the request, opening files that will be refused or have no subscriber, and the file records copied again for each step to Roc.
- **Queries:** `turns`, `allocations`, `effects` and `slow_ticks` for the delivery. `main-wake` for a request is two at any number of files.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Launch.roc` exposes `WindowPresence`, `Event`, and `events : () -> Engine.Ask(Event, [Refused])`, enforcing UTF-8 decoding (`Str.from_utf8`) and the 4,096-byte URL limit.
- [ ] `host/effects/Launch.swift` (`PendingEvents`) buffers up to 16 cold-launch events before `Host` mounts, validates URL schemes against `CFBundleURLTypes`, checks `Grants.files` before opening files, opens them off the main thread by the path of `deliverFiles`, queues `Reopened` from `applicationShouldHandleReopen` (returning `true` when any non-hidden window is `isMiniaturized`, or when no `Launch.events` subscriber is mounted and no window is intentionally `Hidden`), drops late deliveries across `reload`/`cancel`, and sends `SERVICE_FX` `224` / tag `256` frames via `Host.answer`.
- [ ] `models/pending_events.qnt` (all 6 invariants and 4 witnesses) and `host/tests/PendingEventsModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/launch/{correctness,perf}.roc` (`max_growth: Linear`), `examples/todos/tests/star/{correctness,perf}.roc`, and specs for To-Do, Checksum, and launch setup/steps pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/ui.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/SingleInstance.roc`, `roc-native-windows/platform/Boot.roc` (`Facts.launch_files`, `boot_url`), `roc-native-windows/host/src/single_instance.rs`, `roc-native-windows/docs/guide-desktop-integration.adoc`.
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/application(_:open:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationdidfinishlaunching(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldhandlereopen(_:hasvisiblewindows:)
