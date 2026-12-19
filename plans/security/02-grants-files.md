---
title: Put the file picker, drop zone and Save behind Grants.files
area: security
kind: feature
size: S
depends_on: ["Add Grants and refuse services an app did not declare"]
needs_roc_signals_release: no
touches: [platform/Grants.roc, platform/GrantHost.roc, platform/Ui.roc, host/Grants.swift, host/Files.swift, host/Spec.swift, host/tests/GrantsModelTests.swift, models/grants.qnt, tests/star/grants/, tests/apps/grants/, tests/apps/files, tests/apps/audio, tests/apps/surface, tests/apps/workers, examples/checksum, examples/starter, cli/Bundle.roc, docs/grants.adoc, docs/architecture-services.adoc, docs/ui.adoc]
---

An app that takes files from the person using it lists `Grants.files`, and a reviewer reading `grants` can tell that the app touches the person's files at all. Without the grant the host mounts no file button or drop zone and performs no save.

Today files need no declaration. `Ui.file_button` opens an `NSOpenPanel` (`host/Files.swift:422-432`), `Ui.drop_zone` accepts dragged file URLs (`host/Files.swift:438-474`), and `File.save` opens an `NSSavePanel` and writes where the person chose (`host/Files.swift:372-392`). The app holds each file as a handle and never sees a path it can open itself (`host/Files.swift:30-41`).

## Proposed API

```roc
	## Let the app take files the person chooses: `Ui.file_button`,
	## `Ui.drop_zone`, and `File.save` through the save panel. The app
	## receives handles to those files and to nothing else. It cannot open a
	## path.
	files : Grant
```

```roc
grants = Grants.use([Grants.files])
```

The name is Windows' and the scope is narrower. On Windows `Grants.files` also opens a file or folder by path (`Files.open_file_at`, `Files.open_folder_at`), and its manual says a picker alone cannot restrict an app to files the user has chosen (`roc-native-windows/docs/security.adoc`, "Files and folders"). Here the grant covers only what the person chooses. That is what the App Sandbox enforces for a sandboxed app, and it maps to one entitlement, `com.apple.security.files.user-selected.read-write`. If opening by path is added later it takes a grant of its own, which a sandboxed app cannot have.

## Host work

`platform/GrantHost.roc` gains the feature with an empty body. `host/Grants.swift` decodes it.

Files reach an app three ways, and each is checked on the main thread.

- A save. After "Take roc-signals engine 0.10.0 and own the platform's services", `File.save` is a service command (`host/Files.swift:363` serves it today). Its entry in the service table gets the authority `files` with `stop`: a save without the grant is a fatal error, `File.save needs Grants.files in the app's grants`. A command has no result an app could match on, and a silent skip is not allowed.
- A file view. `ui-file-button` and `ui-drop-zone` are elements, so the service table never sees them. Creating one (`makeFileView`, `host/Files.swift:411-418`) without the grant is the same fatal error, naming the file button.
- A delivery. `deliverFiles` (`host/Files.swift:237`) refuses to mint handles without the grant. A spec's `files` and `drop` steps reach it (`host/Spec.swift:272`), so a spec cannot hand an app files its grants do not allow.

Reading a file, taking its digest and making its URL stay free in the table. They take a handle, and holding the handle is the authority.

Worker jobs are not checked. A job reads only files the page sent it and builds temporary files of its own (`platform/Hosted.roc`), so it holds nothing the page was not given.

The requests the files issues add later (`Files.pick_files`, `Files.save_file`, `Files.pick_folder`) are entries in the same table with the authority `files` and an answer of `NotGranted`, each in its own issue.

No framework, library or symbol joins `host/interfaces.json`.

## Modelling

Quint. This issue adds no state machine of its own. It adds the `files` feature to `models/grants.qnt`, a save as one more kind that stops in `dispatch`, and two actions the service table does not see: `makeFileView`, and `deliverFiles` from a panel, a drop or a spec step. One invariant is new, `invNoHandleWithoutGrant`: an instance whose table lacks `files` holds no file handle, whichever source tried to deliver one. One witness joins the others, `specCannotDeliverFilesTest`.

The model stays replay only: every transition is on the main thread. A panel's answer and a drop both arrive there, and a spec's step runs there. `host/tests/GrantsModelTests.swift` gains the three actions and the case `specCannotDeliverFilesTest`. The handle table's own life is `models/handle_table.qnt`, which the tooling and files issues own.

roc-star. The `grant-tables` target in `tests/star/grants/correctness.roc` gains `files` in its generator, so its properties cover a table of several features: `files` listed twice is `ListedTwice`, and the sealed bytes are the same whichever grant comes first. The feature has an empty body, so the sealing workload in `perf.roc` does not change and no workload is added.

## Tests

The apps and fixtures that use files list the grant, and their existing specs pass unchanged, with the fixture files a spec's `files` step names. Nothing touches a real folder.

The fatal paths are two more app files under `stops/` in the fixture `tests/apps/grants`: one mounts a file button with `Grants.none`, and one issues `File.save` with `Grants.none`. Each is run under a one-step spec and must exit with status 1 and its sentence.

## Documentation

- `docs/ui.adoc`, "Grants", reference: the `files` entry, what it covers, and that an app without it that mounts a file button or saves stops with a sentence. `file_button`, `drop_zone` and `File.save` each name the grant and link there.
- `docs/grants.adoc`, "Select grants", how-to: one step for an app that takes files, pointing at Checksum's `grants`.
- `docs/architecture-services.adoc`, "Files", explanation: where the three checks run, why two of them are outside the service table, and why a worker has none.
- Release notes: "An app that uses `Ui.file_button`, `Ui.drop_zone` or `File.save` lists `Grants.files`."

## Examples

Checksum (`examples/checksum`) and Music (`examples/starter`) are where a reader learns this, and both list `Grants.files`. Checksum takes a download and its publisher's checksum, so the comment above its `grants` says the app sees only the files dropped on it or chosen in the panel, and what an app without the grant would do at launch. Music opens songs and lyric files and exports presets; `cli/Bundle.roc` is regenerated. Each app's `README.md` names the grant under "What the app may do" in a sentence and links to "Select grants". Any other app that takes files, as Contacts will when it imports a vCard, lists the grant in the change that adds the file button.

The fixtures that take files list the grant and change nothing else: `tests/apps/files`, `tests/apps/audio`, `tests/apps/surface` and `tests/apps/workers`.

## Open questions

- Whether files need a grant when every file comes from the person's own choice. Windows' design note says an ordinary app should work without a declaration. I recommend the grant: it makes file access visible in the one list a reviewer reads, it names the entitlement a sandboxed app needs, and both platforms then use one word for it.
- A fatal error or a disabled control. I recommend the fatal error. A greyed-out button hides a missing grant until someone presses it.

## References

- roc-native-windows: `docs/security.adoc` ("App-wide permissions", "Files and folders"), `docs/architecture.adoc` ("Start with the user's choice"), `platform/Grants.roc:52-54`.
- `roc-native-windows/models/file_capabilities.qnt`, as precedent for checking that a handle exists only where authority does.
- https://developer.apple.com/documentation/security/app-sandbox (file access entitlements)
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
