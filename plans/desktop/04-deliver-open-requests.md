---
title: Deliver the URLs and files macOS asks an app to open
area: desktop
kind: feature
size: M
depends_on: ["Declare URL schemes and document types in `macos.json`", "Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Launch.roc, platform/main.roc, host/App.swift, host/Launch.swift, host/Files.swift, host/Simulated.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/pending_events.qnt, host/tests/, tests/star/launch/, examples/todos, docs/desktop.adoc, docs/index.adoc, examples/checksum]
---

An app learns when the system asks it to open something: a `roc-todos://task/42` link, a file double-clicked in Finder or dropped on its Dock icon, or a click on its Dock icon while it is running. Today the app delegate implements none of this (`host/App.swift:20-92` has no `application(_:open:)`), so macOS starts the app and the request is lost, and the boot facts always give the location `/` (`host/Boot.swift:112-114`).

## Proposed API

```roc
## What the system asked the app to do, at launch or while it runs.
Launch := [].{

	## - `UrlOpened(url)`: a link with one of the app's URL schemes, at
	##   most 4,096 bytes. A longer one is dropped.
	## - `FilesOpened(received)`: files the user opened with the app, as
	##   handles; `refused` counts those past the app's handle limit.
	## - `Reopened(windows)`: the user opened the app again while it was
	##   running, from Finder or the Dock. `NoneVisible` means it has no
	##   window on screen or in the Dock.
	Event : [
		UrlOpened(Str),
		FilesOpened(Engine.Received),
		Reopened([Visible, NoneVisible]),
	]

	## Every event from the time the app started, in order, while the
	## site that asked is mounted. An event that arrived before the site
	## mounted, such as the link that launched the app, is delivered
	## first. Files require `Grants.files`.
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

This replaces Windows' `SingleInstance`, and little of that module survives. Windows needs a grant, a named mutex and `WM_COPYDATA` to forward a second launch to the first process. macOS already runs one instance of an app for each user: opening it again activates the one that is running and sends it the request. So there is no `Grants.single_instance` and no `app_id`, and the module is named for what is left, the events.

Windows also splits a launch in two, the cold one in the boot facts (`Engine.boot_url`, `boot.launch_files`) and the warm one in `SingleInstance.activations`. After "Take roc-signals engine 0.10.0 and own the platform's services" the platform owns `Boot` and could port Windows' launch section, which that issue leaves to this one. I keep one subscription. Both requests arrive through the same AppKit call, Apple documents that call's timing against launch for files only, and a queue is correct whenever it arrives. An app then has one code path.

`Reopened` is Windows' activation with no URL and no files, named.

## Host work

`AppDelegate` gains `application(_:open:)` and `applicationShouldHandleReopen(_:hasVisibleWindows:)`. Both are called on the main thread. AppKit calls the first before `applicationDidFinishLaunching` when a link or file launched the app, which is before the host exists (`host/App.swift:23-39`), so the delegate appends each request to a queue in a new `host/Launch.swift`. The queue holds at most 16 events. One that arrives when it is full is dropped, with a line on standard error. The queue is a value type, `PendingEvents`, with no AppKit in it, and it holds URLs: a file's handle is minted when its event is delivered, so a dropped event leaks none.

`Launch.events` is a service request that stays open, with Windows' single-instance kind 224 and answer tag 256, recorded in the allocations chapter; each event is a non-final frame. When the engine opens it, the host delivers the queue in order, one turn each through `Host.send`, and from then on delivers each event as it arrives. A reload (`host/App.swift:75-85`) starts a fresh subscription, which sees only later events.

A file URL becomes a `FileEntry` and a minted handle by the path a drop already takes (`host/Files.swift:237-262`), and the answer carries the handles in the service frame's handle list. Folders and unreadable paths are left out. Any other URL is delivered as text if its scheme is one the bundle declares, read from the main bundle's `CFBundleURLTypes`, and dropped otherwise.

`applicationShouldHandleReopen` queues `Reopened` and returns `false`, so AppKit does nothing of its own. Showing a window in response is the app's decision.

No new catalog symbols are expected: both are delegate methods the host implements. The build's audit confirms it.

The bundle must declare the schemes and document types, which "Declare URL schemes and document types in `macos.json`" writes. The user is asked nothing. A bare program (`roc macos.roc dev`, or a spec run) has no `Info.plist`, so the system never sends it a request; specs simulate them.

`macos.roc run` starts the program inside the bundle directly (`cli/App.roc:241`). macOS may not have registered a bundle it has never opened, so a link might not reach an app started that way until the bundle has been opened once from Finder or with `open`.

## Modelling

Quint: `models/pending_events.qnt` covers the queue between the system's requests and the app's subscription. "Deliver notification clicks and action buttons to the app" and "Record opened files in the system's recent documents" reuse the type and the model.

- State: `phase`, one of launching, running and torn down; `queue`, at most 16 events; `sub`, the open subscription's generation or none; `delivered`, each event with the generation it went to; `dropped`; `minted`, the handles made.
- Actions, named as `PendingEvents`' transitions are: `arrive(event)`, `finishLaunching`, `subscribe`, `deliverNext`, `cancel`, `reload` and `teardown`.
- Invariants: the queue never holds more than 16; events are delivered in the order they arrived, each at most once; no event goes to a cancelled subscription or to an engine an earlier reload replaced; an event that arrives while a subscription is open is delivered, and the queue is empty once every pending delivery has run; handles are minted only for delivered events.
- Witness runs: `launchUrlTest`, a URL that arrives before `finishLaunching` is the first thing a later subscription hears; `overflowTest`, 17 arrivals with no subscription deliver 16 and drop one; `reloadTest`, an event after a reload goes to the new subscription alone; `cancelThenArriveTest`, an event with no subscription waits for the next one.

`host/tests/PendingEventsModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk.

The model is replay only: every transition is on the main thread. AppKit calls both delegate methods there, and the notification issue's delegate hops to the main thread before it touches the queue.

roc-star: a new family, `tests/star/launch/`, over the staged `Launch` module. `correctness.roc`: an `Event` decodes from the bytes a writer in the suite produced; a URL over 4,096 bytes never decodes to `UrlOpened`; the decoder answers a tag for any bytes. `perf.roc`: decoding is `Linear` in the URL's bytes and in the number of files.

`examples/todos` gains a `logic/` package with `Link.roc`, the parser for its own links, and suites over it:

- `examples/todos/tests/star/correctness.roc`: `Link.parse(Link.to_str(id))` answers `Ok(id)` for every task id, and `Link.parse` answers a value or an error for any text and never names a task the text does not spell.
- `examples/todos/tests/star/perf.roc`: `Link.parse` is `Linear` in the text's bytes.

## Tests

Setup lines queue a request before mount, as a launching link does: `(launch-url "roc-todos://task/42")` and `(launch-file "tests/fixtures/a.csv")`. Steps deliver one to the running app: `(open-url "…")`, `(open-files "path" …)` and `(reopen)`. These are Windows' `launch-url`, `launch-file` and `second-instance`, with the last split by what it carries. The steps enter the same `PendingEvents` the delegate fills, so a spec runs the real queue and needs no LaunchServices.

Specs cover a URL at launch, a URL while running, a file at launch and a second while running, more files than free handles, and `reopen`.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/desktop.adoc`, "Open files and links from Finder" (how-to): declare a document type or a scheme in `macos.json`, subscribe with `Launch.events`, and handle each event, with Checksum's opened files and To-Do's task links as the code. It walks through Open With on a download, dragging files onto the Dock icon, and `open roc-todos://task/3` from a terminal. It says to develop with `roc macos.roc dev --bundle` ("Develop inside an app bundle with `macos.roc dev --bundle`"), because a bare program receives no requests, and that a bundle may need opening once from Finder before macOS routes links to it.
- `platform/Launch.roc`, doc comments (reference): the three events, that one subscription hears the launch request and every later one, the queue of 16 and what is dropped, the 4,096-byte bound on a URL, that folders are left out, and that a second launch of the app arrives here because macOS runs one instance.
- `docs/ui.adoc`, "The environment at launch" (reference): a pointer to `Launch.events` for the link or file that started the app.
- `docs/specs.adoc`, "Setup" and "Steps" (reference): the two setup lines and three steps.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): the delegate methods, the queue, and why handles are minted at delivery, with a Mermaid sequence diagram of a request that arrives before the engine exists and is delivered when the subscription opens.
- `docs/wire-numbers.adoc`, "Service kinds" and "Service answer tags" (reference): 224 and 256.

Release notes: "New module `Launch`: an app hears the URLs and files macOS asks it to open, and a click on its Dock icon."

## Examples

Two apps carry it.

- Checksum (`examples/checksum`) verifies what Finder hands it. A person chooses Open With > Checksum on a download, or drags files onto the app's Dock icon, and the files are verified as if dropped on the window; a second file opened while the app runs joins the list. The code shows that an opened file and a dropped file reach the same function, and its comments say why there is one subscription for the launch request and later ones.
- To-Do (`examples/todos`) gives each task a link. Opening `roc-todos://task/<id>` from Notes or a terminal brings To-Do forward with the task selected, and a link to a task that was deleted says so in the window. The parser for the link is `logic/Link.roc`, which a reader copies for a scheme of their own.

`Reopened` has no use in either app, since both quit when their window closes; Stopwatch uses it once "Hide a window without closing it, and show it again" lets it keep running with its window hidden. Each app's `README.md` gains one line that links to the how-to.

## Open questions

- Whether the request that launched the app should also be a boot fact, as on Windows (`Engine.boot_url`, `boot.launch_files`). I recommend no: it would give an app two places to look for the same thing. If a link must shape the first frame, add the boot fact later and keep the event.
- Whether these events should enter through the engine's root ingress (`EngineHost.with_root_ingress`) in place of a subscription. I recommend the subscription, which is the shape of Windows' `SingleInstance.activations` and needs nothing the upgrade does not already provide to the host.
- Whether the host should stop a second process started with `open -n` or by running the program directly. I recommend no: it is what the user asked for, and Windows' forwarding has no native equivalent to imitate.
- Whether `run` should start the bundle with `open -W` so the system registers it. I recommend trying it when this lands; `run` is Mac-only, so it may call a macOS program.

## References

- Windows: `platform/SingleInstance.roc`, `platform/Boot.roc` (`Facts.launch_files`, `boot_url`), `host/src/single_instance.rs`, `host/crates/host-desktop/src/launch.rs`, `docs/guide-desktop-integration.adoc` ("Single-instance activation, custom URLs, and launch files").
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/application(_:open:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationdidfinishlaunching(_:) for the order of the two calls at launch.
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldhandlereopen(_:hasvisiblewindows:)
