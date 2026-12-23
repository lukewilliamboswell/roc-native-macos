---
title: Put the file picker, drop zone and Save behind Grants.files
area: security
kind: feature
size: S
depends_on: ["Add Grants and refuse services an app did not declare", "Give each element kind one file for its view, attributes and events"]
needs_roc_signals_release: no
touches: [platform/Grants.roc, platform/GrantHost.roc, host/core/GrantTable.swift, host/app/Grants.swift, host/effects/Effects.swift, host/effects/Files.swift, host/elements/FileButtonKind.swift, host/elements/DropZoneKind.swift, host/elements/PasteFilesKind.swift, host/driver/Spec.swift, host/tests/GrantsModelTests.swift, models/grants.qnt, tests/star/grants/, tests/apps/grants/, tests/apps/files, tests/apps/audio, tests/apps/surface, tests/apps/workers, examples/checksum, examples/starter, cli/Bundle.roc, docs/grants.adoc, docs/services.adoc, docs/ui.adoc, docs/architecture-services.adoc, docs/search-config.tsv]
---

An app that takes files from the user declares `Grants.files`, so anyone reviewing `grants` sees immediately whether the app touches user files. Without `Grants.files`, the host refuses to mount `Ui.file_button`, `Ui.drop_zone`, or `Ui.paste_files`, and `Files.save_file` answers `NotGranted`.

Today file access needs no declaration: `Ui.file_button` opens `NSOpenPanel`, `Ui.drop_zone` accepts dragged files, and `Files.save_file` opens `NSSavePanel` (`host/effects/FileService.swift`). The app receives opaque handles and no paths.

## Proposed API

Added to `platform/Grants.roc`:

```roc
	## Let the app take files the person chooses: `Ui.file_button`,
	## `Ui.drop_zone`, `Ui.paste_files`, and file pick/save/folder/bookmark
	## requests. The app receives handles to user-chosen items and cannot
	## open an arbitrary path.
	files : Grant
```

```roc
grants = Grants.use([Grants.files])
```

The name matches Windows while keeping a narrower scope: on Windows `Grants.files` also permits opening paths directly (`Files.open_file_at`), whereas on macOS `Grants.files` covers only user-selected items and maps directly to the App Sandbox entitlement `com.apple.security.files.user-selected.read-write`. Opening arbitrary paths would require a separate grant that a sandboxed app cannot hold.

## Host work

`platform/GrantHost.roc` adds the `.files` feature tag with an empty sealed body, and `GrantTable` (`host/core/GrantTable.swift`) decodes it into the immutable sealed feature set.

Files enter or save on `@MainActor` through three enforcement points:

- In `ServiceTable` (`host/effects/Effects.swift`), `Files.save_file` (kind `65`), which is free until this change, receives `Authority.grant(.files, denied: .answer([253]))`. Its `SaveError` gains `NotGranted`, and every app that names each error says what to do. Later file asks (`Files.pick_files`, `Files.pick_folder`, `Files.drag_out`, `Files.quick_look`, `Files.bookmark`, `Files.replace_file`) use the same authority.
- On element mounting, `FileButtonKind.make`, `DropZoneKind.make`, and `PasteFilesKind.make` (`host/elements/`) check `Grants.has(.files)` on `@MainActor` and stop via `fatal("<control> needs Grants.files in the app's grants")` if missing.
- At delivery, `Host.deliverFiles` (`host/effects/Files.swift`) asserts `Grants.has(.files)` before minting handles, so neither AppKit events nor spec steps (`(files …)`, `(drop …)`, `(paste-files …)` in `host/driver/Spec.swift`) can hand file handles to an app without the grant.

Reading (`11`), digesting (`13`), `object_url` (`14`), and `Files.open_asset` stay `.free` in `ServiceTable`: reads/digests/URLs require an existing handle, and packaged assets belong to the app bundle. Worker jobs likewise need no check because a job receives only handles already held by the page and builds private temporary files.

No framework, library, or symbol joins `host/interfaces.json`.

## Modelling

Quint. Extends `models/grants.qnt`:

- Adds the `files` feature, `Files.save_file` as an `.answer` kind in `dispatch`, and two non-service actions (`makeFileView` and `deliverFiles` from panel, drop, paste, or spec).
- Adds invariant `invNoHandleWithoutGrant`: an instance whose sealed table lacks `files` never holds a user file handle from any source.
- Adds witness `specCannotDeliverFilesTest` and its replay case in `host/tests/GrantsModelTests.swift`.

Replay only: every transition runs on `@MainActor`.

roc-star. `tests/star/grants/correctness.roc` (`grant-tables`) adds `files` to its generator, verifying `ListedTwice` when repeated and canonical order-independent sealing.

## Tests

- Existing apps and fixtures using files add `Grants.files` and pass specs unchanged.
- `tests/apps/grants/stops/` adds an app run under a one-step spec that must exit with status `1` and its exact sentence: it mounts `Ui.file_button` with `Grants.none`. `tests/apps/grants` shows that `Files.save_file` answers `NotGranted` without a panel.
- `host/tests/GrantsModelTests.swift` verifies `ServiceTable` authority alignment and `specCannotDeliverFilesTest` in plain, ASan, and TSan builds.

## Documentation

- `docs/services.adoc` ("Grants", reference): document `Grants.files`, what it covers, and `fatal` vs `NotGranted` (`253`) behavior; link from "Files" in `docs/services.adoc` and `Ui.file_button`/`Ui.drop_zone`/`Ui.paste_files` in `docs/ui.adoc`.
- `docs/grants.adoc` ("Select grants", how-to): add a step for apps taking user files, pointing at Checksum's `grants`.
- `docs/architecture-services.adoc` ("Files", explanation): explain the three enforcement points (service table, element kinds, `deliverFiles`) and why workers need no separate file grant.
- `docs/search-config.tsv`: add `Grants.files`.
- Release notes: "An app that uses `Ui.file_button`, `Ui.drop_zone`, `Ui.paste_files`, or `Files.save_file` lists `Grants.files`."

## Examples

Checksum (`examples/checksum`) and Music (`examples/starter`) both list `Grants.files`. Checksum comments on its `grants` declaration explain that the app accesses only user-dropped or panel-picked files and stops at mount without the grant. Music's `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`. Each app's `README.md` summarizes the grant under "What the app may do" and links to `docs/grants.adoc`. Fixtures (`tests/apps/files`, `tests/apps/audio`, `tests/apps/surface`, `tests/apps/workers`) declare `Grants.files`.

## Decisions

- **Require `Grants.files` for user-chosen files**: Keep `Grants.files` explicit rather than omitting a grant for picker/drop controls. It makes file capability visible in `grants`, maps one-to-one to the App Sandbox user-selected-files entitlement, and keeps one cross-platform name with Windows.
- **Fail via `fatal` instead of disabling ungranted file controls**: Stop with a clear sentence when an app mounts a file picker or saves without `Grants.files` rather than silently dimming a button, surfacing missing declarations immediately in tests and development.

## Performance

- **What can grow:** file controls mounted and files delivered at once. The grant check must be a constant lookup, never work for each file or each sealed origin.
- **Record:** the Checksum and Music specs that pick and drop files, as they stand, compared with a capture from before the change. A scenario in `bench/app` mounts 10, 100 and 1,000 rows that hold a drop zone or file button.
- **Expected cost:** no new turns, commands, views, allocations or wakeups. `compare` against the earlier capture should show the same counts for mount and for delivery. The check is one set lookup when a control is made and one for each delivery.
- **Look for:** the sealed table decoded again at each check, a check for every file inside a delivery, and a refusal message built when nothing is refused.
- **Queries:** `compare`, `syncs`, `turns` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Grants.files` is exposed in `platform/Grants.roc`, sealed in `platform/GrantHost.roc`, and decoded by `GrantTable` (`host/core/GrantTable.swift`).
- [ ] `ServiceTable` marks `Files.save_file` (`65`) `.grant(.files, denied: .answer([253]))` and keeps `11, 13, 14` `.free`; `FileButtonKind`, `DropZoneKind`, `PasteFilesKind`, and `Host.deliverFiles` stop via `fatal` when `Grants.files` is absent (including spec delivery).
- [ ] `models/grants.qnt` (`invNoHandleWithoutGrant`, `specCannotDeliverFilesTest`), `host/tests/GrantsModelTests.swift`, and `tests/star/grants/correctness.roc` pass.
- [ ] `tests/apps/grants/stops/` fails with exit code `1` and expected sentences; `examples/checksum`, `examples/starter` (with `cli/Bundle.roc` regenerated), and `tests/apps/*` specs pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows: `docs/security.adoc` ("App-wide permissions", "Files and folders"), `docs/architecture.adoc` ("Start with the user's choice"), `platform/Grants.roc:52-54`.
- `roc-native-windows/models/file_capabilities.qnt` (precedent for bounding handles by authority).
- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
