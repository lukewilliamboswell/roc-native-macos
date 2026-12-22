---
title: Open URLs and files in other apps, and reveal files in Finder
area: desktop
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Hold files by descriptor and raise the handle cap to 4096", "Check pure Roc with roc-star correctness and performance suites", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Workspace.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/core/GrantTable.swift, host/app/Grants.swift, host/effects/Workspace.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/grants.adoc, docs/search-config.tsv, tests/star/workspace/, docs/desktop.adoc, docs/index.adoc, examples/checksum, examples/releases, tests/apps/files]
---

An app can open a web page in the default browser, start an email, open a held file in its default app, or reveal files in Finder. Today navigation commands are unused (`host/effects/Effects.swift` rejects legacy `NAV` 15) and nothing in the host uses `NSWorkspace`.

## Proposed API

```roc
## Hand a URL or a file to the app macOS chooses for it.
## Requires `Grants.open_urls`.
Workspace := [].{

	## Open `url` (at most 4,096 UTF-8 bytes) in its default app.
	## Allows `http`, `https`, and `mailto` plus any extra schemes listed
	## in `Grants.open_urls`. Dangerous schemes (`file`, `javascript`,
	## `vbscript`, `data`, `blob`, `about`, `applescript`, `x-apple-script`)
	## are always refused with `SchemeNotAllowed`. `NoApp` means no
	## installed app handles the URL.
	open_url : Str -> Engine.Ask({}, [NotGranted, InvalidUrl, SchemeNotAllowed, NoApp, Failed, Refused])

	## Open a whole file handle the app holds in that file's default app.
	open_file : Engine.File -> Engine.Ask({}, [NotGranted, NotWholeFile, FileGone, NoApp, Failed, Refused])

	## Reveal 1 to 256 whole files selected in a Finder window.
	reveal_files : List(Engine.File) -> Engine.Ask({}, [NotGranted, NoFiles, TooManyFiles, NotWholeFile, FileGone, Refused])
}
```

In `platform/Grants.roc`:

```roc
	## Allow `Workspace.open_url` (for `http`, `https`, `mailto`, plus up
	## to 64 extra RFC 3986 schemes listed in `schemes`), `Workspace.open_file`,
	## and `Workspace.reveal_files`.
	##
	## Fails `Grants.check` if any scheme is malformed, duplicated, or
	## forbidden (`file`, `javascript`, `vbscript`, `data`, `blob`, `about`,
	## `applescript`, `x-apple-script`).
	open_urls : { schemes : List(Str) } -> Grant
```

```roc
Engine.on_post(
	cells.help_requested.signal(),
	|_| [Workspace.open_url("https://example.com/help")],
	Engine.ignore({}),
)
```

An app opens files only through `Engine.File` handles granted by the user. `open_url` rejects `file:` and script schemes (`javascript:`, `vbscript:`, `applescript:`, `data:`) in pure Roc at request construction, in `GrantHost.seal` at app boot, and again in the Swift host.

## Host work

`WorkspaceService` (`host/effects/Workspace.swift`, `@MainActor`) registers in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.openUrls, denied: .answer([253]))`.

The three `SERVICE_FX` (`32`) kinds and `Host.answer` tags (`terminal = 1`):

| Function | `kind` (`UInt16`) | Body | Answer tags |
|---|---|---|---|
| `open_url` | `228` | `url:str` | `260` `WorkspaceOk`, `261` (`reason:u8`) |
| `open_file` | `229` | 1 file handle | `260` `WorkspaceOk`, `261` (`reason:u8`) |
| `reveal_files` | `230` | `nhandles` file handles | `260` `WorkspaceOk`, `261` (`reason:u8`) |

Error `reason:u8` codes on tag `261`: `1` `InvalidUrl`, `2` `SchemeNotAllowed`, `3` `NoApp`, `4` `Failed`, `5` `FileGone`.

For `open_url`, Roc validates length `1..4,096` UTF-8 bytes, absence of control/whitespace/NUL bytes, RFC 3986 scheme syntax (`[a-z][a-z0-9+.-]*` after ASCII lowercasing), and unconditional refusal of forbidden schemes before building a request. On the host, `WorkspaceService` parses `URL(string:)` (`InvalidUrl` if nil or empty host for `http`/`https`), checks the lowercased scheme against `["http", "https", "mailto"]` union the sealed `GrantTable` extra schemes (`SchemeNotAllowed` if outside), checks `NSWorkspace.shared.urlForApplication(toOpen: url) != nil` (`NoApp` if nil), and calls `NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in ... }`. Because AppKit does not specify the completion queue, the callback hops via `Task { @MainActor in ... }`, re-checks `Requests` cancellation/reload, and answers `WorkspaceOk` or `Failed`.

For `open_file`, Roc refuses slices locally (`NotWholeFile`). Host resolves the `FileEntry`, queries its current path via `fcntl(fd, F_GETPATH)` + `stat` (`FileGone` if missing), checks `urlForApplication(toOpen:)` (`NoApp`), and opens via `NSWorkspace.shared.open(_:configuration:completionHandler:)` with the same `@MainActor` hop and cancellation check.

For `reveal_files`, Roc refuses `[]` (`NoFiles`), `> 256` (`TooManyFiles`), or any slice (`NotWholeFile`) locally. Host resolves every token to its current `NSURL(fileURLWithPath:)` via `F_GETPATH` + `stat` (`FileGone` if any file is gone), calls `NSWorkspace.shared.activateFileViewerSelecting(urls)`, and answers `WorkspaceOk` via `Host.post`.

`host/interfaces.json` adds under AppKit: `NSWorkspace` and `NSWorkspaceOpenConfiguration` (evidence: Apple `NSWorkspace` and `NSWorkspace.OpenConfiguration` docs pages). No `Info.plist` keys, entitlements, or user prompts are added.

## Modelling

Quint: none. Every request is one-shot with no persistent host state across calls; completion-vs-cancel ordering is already modeled by `models/service_requests.qnt`.

roc-star: new family `tests/star/workspace/` over `Workspace` and `tests/star/grants/` coverage for `Grants.open_urls`.

`tests/star/workspace/correctness.roc` checks:

- Pure scheme parser matches an independent RFC 3986 scheme predicate across arbitrary strings, rejecting whitespace, control bytes, empty strings, and `> 4,096` byte URLs with `InvalidUrl`.
- Forbidden schemes (`file`, `javascript`, `vbscript`, `data`, `blob`, `about`, `applescript`, `x-apple-script`) are refused in every case combination (such as `FILE://`, `JaVaScRiPt:`) by both `Workspace.open_url` and `Grants.check(Grants.use([Grants.open_urls({ schemes: [...] })]))`.
- `Workspace.scheme_allowed(scheme, granted_schemes)` returns allowed iff `scheme` is in defaults (`http`, `https`, `mailto`) or case-insensitively in `granted_schemes` and not forbidden.
- Locally refused `open_url`, `open_file`, and `reveal_files` inputs build zero requests; answer decoders are total over arbitrary bytes.

`perf.roc` checks `max_growth: Linear` in URL length (up to 4,096 bytes) and in granted scheme count (1 to 64 schemes via `Dict` / linear scan).

## Tests

Spec mode never launches external apps or Finder. Requests are intercepted in `host/driver/Simulated.swift`:

- Default answer is `Ok({})`; `(stub-open no-app)` or `(stub-open failed)` stages the next answer.
- `(expect-opened-url "https://...")`, `(expect-opened-file "name")`, and `(expect-revealed "name" ...)` check recorded requests in order.

Specs in `tests/apps/files` cover allowed `http`/`https`/`mailto` URLs, `file:` / `javascript:` refusal (`SchemeNotAllowed`), ungranted custom scheme refusal, `open_file` (including `NotWholeFile` and unlinked `FileGone` via `:scratch` delete), `reveal_files` (`NoFiles`, `TooManyFiles`, `FileGone`), `(stub-open no-app)`, and missing `Grants.open_urls` (`NotGranted`). Releases (`examples/releases`) and Checksum (`examples/checksum`) test View on GitHub and Show in Finder.

## Documentation

- `docs/desktop.adoc`, "Open a link or a file in another app" (how-to): open a release link in the browser (Releases) and reveal a downloaded file in Finder (Checksum), including how to allow extra schemes via `Grants.open_urls`.
- `docs/services.adoc`, "Workspace" (reference), and `platform/Workspace.roc` doc comments: document all three functions, default allowlist (`http`, `https`, `mailto`), forbidden schemes, handle-only file opening, limits (4,096 bytes, 256 files), and every error tag.
- `docs/grants.adoc`: document `Grants.open_urls`.
- `docs/specs.adoc`, "Steps" and "Expectations": document `stub-open`, `expect-opened-url`, `expect-opened-file`, and `expect-revealed`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `228..230` and answer tags `260`, `261`.
- `docs/search-config.tsv`: add `Workspace` entries.

Release notes: "New module `Workspace`: open allowed URLs or held files in their default apps, and reveal files in Finder behind `Grants.open_urls`."

## Examples

- Checksum (`examples/checksum`): each row adds Show in Finder (`Workspace.reveal_files`), displaying an error note if the file is gone.
- Releases (`examples/releases`): View on GitHub opens the release page via `Workspace.open_url`, explicitly demonstrating why untrusted URL schemes from remote JSON are refused.

`open_file` is covered in `tests/apps/files`. Each modified example's `README.md` adds one line linking to the how-to.

## Decisions

- **Allow only `http`, `https`, and `mailto` by default, with `Grants.open_urls` for explicit extras**: Arbitrary schemes let untrusted content invoke local helper apps or script handlers; `file`, `javascript`, `vbscript`, `data`, `blob`, `about`, `applescript`, and `x-apple-script` stay unconditionally blocked.
- **Keep link elements separate from `Workspace`**: `Ui.link` belongs in controls and emits a press event; apps use `Workspace.open_url` in an effect plan when pressed.

## Performance

- **What can grow:** Files passed to `reveal_files` (at most 256), the length of a URL (at most 4,096 bytes) and granted schemes (at most 64). Nothing depends on the app's own data.
- **Record:** The `tests/apps/files`, Checksum and Releases specs, and a scenario in `bench/app` that reveals 1, 16 and 256 files. The roc-star `tests/star/workspace` workloads keep linear growth.
- **Expected cost:** 1 turn to ask and 1 to answer, 1 `effects` row, no views, no layout and nothing while idle. Allocations are fixed for a URL and linear in the files.
- **Look for:** Resolving a file's path more than once, rebuilding the granted scheme set for each request, and the main thread waiting on Launch Services to open an app.
- **Queries:** `turns`, `effects`, `allocations` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Workspace.roc` and `platform/Grants.roc` expose `open_url`, `open_file`, `reveal_files`, and `Grants.open_urls`, validating URL length (<= 4,096), RFC 3986 scheme syntax, forbidden schemes, whole files, and file counts (1..256) in pure Roc and `GrantHost`.
- [ ] `host/effects/Workspace.swift` registers kinds `228..230` with `Authority.grant(.openUrls, denied: .answer([253]))`, verifies schemes against `GrantTable`, checks `Requests` cancellation after the `@MainActor` hop, and resolves held file descriptors via `F_GETPATH`.
- [ ] `host/interfaces.json` adds `NSWorkspace` and `NSWorkspaceOpenConfiguration` with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `tests/star/workspace/{correctness,perf}.roc` (`max_growth: Linear`), `tests/star/grants/correctness.roc`, `tests/apps/files` specs, and Checksum/Releases specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Ui.roc` (`Ui.link`).
- https://developer.apple.com/documentation/appkit/nsworkspace
- https://developer.apple.com/documentation/appkit/nsworkspace/open(_:configuration:completionhandler:)
- https://developer.apple.com/documentation/appkit/nsworkspace/urlforapplication(toopen:)
- https://developer.apple.com/documentation/appkit/nsworkspace/activatefileviewerselecting(_:)
