---
title: Add a security chapter that states what grants protect and what they do not
area: security
kind: docs
size: M
depends_on: ["Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Make a Developer ID app ignore the ROC_ development variables"]
needs_roc_signals_release: no
touches: [docs/security.adoc, docs/index.adoc, docs/grants.adoc, docs/ui.adoc, docs/architecture.adoc, docs/contributing.adoc, SECURITY.md, AGENTS.md]
---

An app author reviewing a dependency, or someone deciding whether to ship on this platform, can read in one chapter what each grant allows, what the host checks, and what is left to the author and to macOS. Today the manual has four chapters and none on security (`docs/index.adoc:19-25`). `SECURITY.md` says only that the project is a proof of concept that should not handle untrusted input (`SECURITY.md:3-4`), and the facts a reader needs are spread over the distribution section (`docs/apps.adoc:1171-1205`) and the architecture chapter's "HTTP" and "Files".

## Host work

None. The chapter documents behaviour the three issues it depends on add.

## Modelling

Quint. This issue adds no state machine and no model. It ties each claim in the chapter to the invariant that checks it, in a table like the one in `roc-native-windows/models/README.md`: "nothing widens the list" to `invWriteOnce` and `invReloadCannotWiden` in `models/grants.qnt`, "a spec cannot grant" to `invCheckBeforeHandler` and `invNoHandleWithoutGrant` there, and "a redirect is checked like a request" to `invOnlyGrantedOriginsContacted` in `models/http_transfer.qnt` once "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" has added it, and to `host/tests/HttpOriginTests.swift` until then. A claim with no invariant and no test behind it is cut from the chapter or becomes an issue.

roc-star. This issue adds no Roc. The same table names the `grant-origins` and `grant-tables` targets of `tests/star/grants/correctness.roc` beside the origin grammar and the limit of 64.

## Tests

`blueprint run docs` builds the manual with the new chapter, and `.github/workflows/docs.yml` runs it on the pull request. Every `path:line` and constant in the chapter is checked against the host when the chapter is written, and each cross-reference resolves. Nothing here needs a device or a network.

## Documentation

`docs/security.adoc` is a chapter, one file directly under `docs/`, included from `docs/index.adoc` at its row in the chapter map. Its one purpose is explanation: why the platform is built this way and what a reader may rely on. It holds no steps and no catalogue. The steps stay in `docs/grants.adoc`, "Select grants", and the exact facts stay in `docs/ui.adoc`, "Grants"; the chapter links to both. It states the threat model as plainly as `roc-native-windows/docs/security.adoc` does, and every number comes from a constant in the host, named beside it.

1. What a grant is. The `grants` export is read once before the window opens, and nothing read at run time widens the list.
2. How the host checks access. Every service request passes one table that names the grant its kind needs, and the check runs there, in the host, before the handler and before a spec's fixture. A file reaches the app only as a handle from a picker or a drop, and the app has no call that takes a path. Page code and worker jobs have different effects, and a hosted function called outside a job stops the app (`host/Workers.swift:129`).
3. Why an origin is exact. What an origin list protects, why a redirect is checked like a request, and what App Transport Security adds beneath it.
4. Trust boundaries and threat model, in two lists, with a Mermaid diagram of the boundaries: app code and its dependencies, the engine, the host's service table, and macOS beyond it.
5. What follows for an author, each with its reason: keep logic in a package with no platform import, as the starter's `logic/` does; keep the origin list in committed source; pass a `File` to a helper instead of widening a grant; treat a change to `grants` or to `macos.json` as a security change in review.
6. What checks each claim, the table from "Modelling".

What grants protect against:

- A dependency reaching a service the app did not grant. A package the app imports cannot fetch from an origin outside `Grants.http`, start a worker task without `Grants.workers`, or mount a file picker without `Grants.files`.
- Data steering a request. A URL from a server's answer or a redirect is checked against the same list as one the app wrote.
- Widening at run time. The list is sealed before the window opens. A Developer ID app reads no `ROC_*` variable, and no file beside the program carries policy.
- A forged grant. `Grant` and `Config` are opaque, and the fixture `tests/apps/grants/` proves app code cannot build one.
- Path confusion. There is no path to confuse: the app holds handles, and an asset name that leaves `assets/` is refused (`host/Assets.swift:39-40`).
- Exhaustion. 64 origins a grant, 64 file handles an instance (`host/Files.swift:47`), a 16 MiB response body and a 600 s timeout cap (`host/Http.swift:27-33`), 256 MiB a file read (`host/Files.swift:209`) and a job's output (`host/Workers.swift:832`), and at most 8 worker threads unless `ROC_WORKERS` raises it, to 64 at most (`host/Workers.swift:838-841`). A job that crashes takes down its own instance only.

What still depends on the author and on macOS:

- Shared authority. Every package the app imports can use every grant the app lists.
- Process isolation. Without the App Sandbox the app runs with the person's full rights, and a fault in the host or in a system library is not contained by a grant. With it, the kernel enforces the entitlements the tool signed in.
- Linking. Every app links the whole host and loads every library in the catalog, whatever it grants. Roc's macOS link loads all of `libhost.a` and every framework stub, so the Windows guarantee that an ungranted service is absent from the executable has no counterpart here.
- Secrets and stored data. Anything compiled into the program can be read out of it. Local storage is a plain `UserDefaults` property list (`host/Boot.swift:49-70`), and a request with `Include` credentials uses the shared cookie store (`host/Http.swift:72-75`).
- Transport. URLSession checks certificates against the system's trust store and answers authentication challenges by its defaults. The host pins nothing.
- An ad hoc app. It carries no identity, and macOS warns the first time it opens.
- Development runs. `roc src/main.roc` loads code that the compiler publishes while the app runs, and Reload exists only in a bare program (`host/App.swift:91`). Neither is part of a packaged app.

Around the chapter:

- `SECURITY.md` gives the private reporting channel and keeps its warning. It gains one line that points to the chapter and takes on none of its content.
- `AGENTS.md` lists the chapter under "Where things go", adds `docs/ui.adoc` and `docs/security.adoc` to the docs kept in step with `platform/Grants.roc`, and gains one invariant: every entry of the host's service table states the grant its kind needs, the check runs there before a handler or a spec fixture, and a spec can stand in for the outside world only after that check.
- `docs/contributing.adoc` gains "Review a feature's authority", a how-to: what a pull request that adds a service must state, which is the grant, the thread each check runs on, what untrusted data can choose, what bounds it, and the invariant that checks it.
- `docs/grants.adoc`, "Select grants", and `docs/ui.adoc`, "Grants", each gain one link to the chapter for the reasons behind their rules. Neither repeats them.
- Release notes: "The manual has a Security chapter."

"Let an app opt in to the App Sandbox" adds the sandbox's section to the chapter in its own change.

## Examples

This ships with no example and no fixture. The chapter's patterns point at code a reader can open and the gate builds: the `grants` line of Releases (`examples/releases`) for an origin list, Checksum (`examples/checksum`) for `Grants.files`, and the `logic/` package of Music (`examples/starter`) as logic that imports no platform module.

## Open questions

- Whether to write the chapter before the sandbox exists. I recommend yes. The lists above are true today, and saying plainly that an unsandboxed app is not isolated is the most useful sentence in it.
- Whether the linking gap should become an issue for roc-lang/roc. I recommend no for now. AppKit depends on many system frameworks of its own, so an import left out of one program removes little; that should be measured before anyone asks the compiler to change.

## References

- roc-native-windows: `docs/security.adoc` (all of it, and "Trust boundaries and threat model" most), `docs/architecture.adoc` ("Authority at the application boundary", "Security of each feature"), `docs/contributing.adoc` ("Review each feature's security model"), `models/README.md` ("Models and crates").
- roc-lang/roc: `src/cli/linker.zig` (`-force_load` of a macOS platform archive; `discoverAndLinkFrameworks`).
- https://developer.apple.com/documentation/security/hardened-runtime
- https://developer.apple.com/documentation/security/app-sandbox
