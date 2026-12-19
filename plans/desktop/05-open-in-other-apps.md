---
title: Open URLs and files in other apps, and reveal files in Finder
area: desktop
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Workspace.roc, platform/main.roc, host/Workspace.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, tests/star/workspace/, docs/desktop.adoc, docs/index.adoc, examples/checksum, examples/releases, tests/apps/files]
---

An app can open a web page in the user's browser, start a mail message, open a file it holds in that file's default app, and show a file in Finder. Today it can do none of these: the host accepts the engine's navigation command and discards it (`host/Host.swift:373-374`), and nothing in the host uses `NSWorkspace`.

## Proposed API

```roc
## Hand a URL or a file to the app macOS chooses for it.
Workspace := [].{

	## Open `url` in its default app. Only `http`, `https` and `mailto`
	## are opened unless `Grants.open_urls` names more schemes; `file` is
	## never one of them. `NoApp` means nothing on this Mac opens it.
	open_url : Str -> Engine.Ask({}, [NotGranted, InvalidUrl, SchemeNotAllowed, NoApp, Failed, Refused])

	## Open a file the app holds in that file's default app.
	open_file : Engine.File -> Engine.Ask({}, [NotGranted, NotWholeFile, FileGone, NoApp, Failed, Refused])

	## Show the files selected in a Finder window.
	reveal_files : List(Engine.File) -> Engine.Ask({}, [NotGranted, FileGone, Refused])
}
```

```roc
Engine.on_post(
	cells.help_requested.signal(),
	|_| [Workspace.open_url("https://example.com/help")],
	Engine.ignore({}),
)
```

Windows has no module for this, so there is no name to keep. The module is named for `NSWorkspace`, the AppKit object that does the work.

An app opens a file only through a handle the user gave it. `open_url` refuses `file:` URLs so that a string cannot name a path the user never chose. The scheme check is a pure Roc function with its own `expect`s, and the host checks again.

## Host work

A new `host/Workspace.swift`, on the main thread.

`open_url` parses the text with `URL(string:)`, asks `NSWorkspace.shared.urlForApplication(toOpen:)` and answers `NoApp` when there is none, then calls `open(_:configuration:completionHandler:)`. Apple does not say which queue runs the completion handler, so it hops to the main queue with `DispatchQueue.main.async` and answers there through `Host.send`. An error answers `Failed`.

`open_file` resolves the token to its `FileEntry` and opens the file URL the same way. `reveal_files` calls `activateFileViewerSelecting(_:)`, which returns nothing, and answers once it has been called.

Each is a service request with a new kind, in a range the allocations chapter reserves for `Workspace`; Windows has none to keep. `host/interfaces.json` gains the AppKit classes `NSWorkspace` and `NSWorkspaceOpenConfiguration`. No new library.

Nothing is declared in the bundle and the user is asked nothing. Under the hardened runtime no entitlement is needed.

## Modelling

Quint: none. Each request is performed once and answered once, and the host keeps no state from one request to the next. The completion handler's hop to the main queue is the hop every service answer makes, which `models/service_requests.qnt` in "Take roc-signals engine 0.10.0 and own the platform's services" covers.

roc-star: a new family, `tests/star/workspace/`, over the staged `Workspace` module.

`correctness.roc` holds these properties of the scheme check:

- It agrees with a second reading of RFC 3986's scheme grammar written in the suite, for any text.
- `file` is refused under every generated grant, in any letter case.
- A scheme is allowed exactly when it is one of the three defaults or the grant lists it, compared without regard to case.
- A refused URL builds no request.

`perf.roc`: the check is `Linear` in the URL's bytes, and `Linear` in the number of schemes a grant lists.

## Tests

In a spec nothing is opened. The requests are recorded and answered `Ok`, and `(stub-open no-app)` or `(stub-open failed)` stages a different answer for the next one. `(expect-opened-url "https://…")`, `(expect-opened-file "name")` and `(expect-revealed "name" …)` check what was asked.

A spec covers an allowed URL, a `file:` URL answering `SchemeNotAllowed`, a scheme outside the grant, and a file that was deleted after it was picked.

`open_file` has no example that uses it, so the fixture `tests/apps/files` gains an Open button and a spec for it.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/desktop.adoc`, "Open a link or a file in another app" (how-to): open a web page from a button, with Releases' View on GitHub as the code, and show a file in Finder, with Checksum's Show in Finder. It says how to allow a scheme beyond the three defaults with `Grants.open_urls`.
- `platform/Workspace.roc`, doc comments (reference): the three functions, the default schemes, that `file:` is never opened by text and why, that a file is opened only through a handle the user gave, and each error tag.
- `docs/specs.adoc`, "Steps" and "Expectations" (reference): the stub and the three expectations.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): the `Workspace` range.

Release notes: "New module `Workspace`: open a URL or a file in its default app, and reveal files in Finder."

## Examples

Two apps carry it.

- Checksum (`examples/checksum`): each row gains Show in Finder, which is what a person wants after learning that a download does not match, to delete it or fetch it again. The code shows a file handle passed to an effect and what the app says when the file has gone.
- Releases (`examples/releases`): View on GitHub opens the selected release's page in the browser. The code shows the scheme check refusing a URL the API returned that is not `https`, with a comment on why an app should not open whatever a server sends.

`open_file` ships with the fixture `tests/apps/files` and no example. Each app's `README.md` gains one line that links to the how-to. Releases comes from "Replace http-fetch with Releases, a browser of a project's releases" and Checksum from "Replace file-inspector with Checksum, an app that verifies downloads"; whichever of each pair lands second adds the button.

## Open questions

- The default schemes. I recommend `http`, `https` and `mailto`, with any other named in the grant, so a link in app data cannot start an arbitrary app.
- Whether a link control belongs here. I recommend leaving it to the controls work: Windows' `Ui.link` only reports a press, and with this module a button's handler can open the URL.

## References

- Windows: no equivalent module; `platform/Ui.roc` has `Ui.link`, which reports a press and opens nothing.
- https://developer.apple.com/documentation/appkit/nsworkspace
- https://developer.apple.com/documentation/appkit/nsworkspace/open(_:configuration:completionhandler:)
- https://developer.apple.com/documentation/appkit/nsworkspace/urlforapplication(toopen:)
- https://developer.apple.com/documentation/appkit/nsworkspace/activatefileviewerselecting(_:)
