---
title: Save changes back to a file the user opened
area: files
kind: feature
size: M
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Keep a `File` between launches"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/bridging.h, host/core/ServicePolicy.swift, host/effects/FileService.swift, host/effects/FileWriter.swift, host/effects/Files.swift, host/driver/Spec.swift, host/tests/, cli/Spec.roc, scripts/src/Spec.roc, scripts/src/Repo.roc, tests/apps/files, docs/files.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

This plan waits for an example that edits documents, and isn't built before that. None of today's examples has a use for it.
Music's *Import…* copies a preset into its own library, where *Save* keeps it, Contacts and To-Do have a database, and Checksum
makes a new report.

With it, a person opens a file, changes it and presses Command-S, and the same file has the change. Today every save opens a
panel, in which they choose the old file again and confirm that it is replaced.

## Proposed API

In `platform/Files.roc`, in the form of `save_file`:

```roc
	SaveBackProps := {
		## The file to replace: one that the user opened, or that an earlier
		## `save_back` or `save_file` answered with.
		to : File,
		## What to do when another app has changed or replaced it since.
		when_changed : [Refuse, Overwrite] ?? Refuse,
	}

	## `Changed`: another app has changed the file, and nothing was written.
	## `NotSaved`: `to` is no file of the user's, but an asset, a stored file, one
	## that a job made, or a part of a file. The others are those of `SaveError`.
	SaveBackError : [Changed, NotSaved, Unreadable, AccessDenied, DiskFull, TooManyHandles, Unavailable, NotGranted, Refused]

	save_back : File, SaveBackProps -> Engine.Ask(File, SaveBackError)
```

```roc
Engine.on_post(
	|{ made, opened }| [Files.save_back(made, { to: opened })],
	Engine.react(|_, answer| match answer {
		Ok(saved) => [document.set(Opened(saved))]
		Err(Changed) => [question.set(ChangedElsewhere)]
		Err(_) => [notice.set("The file was not saved. Choose File > Save As.")]
	}),
)
```

A job makes the contents, as for `save_file`. The file to replace has a name in the record, because two `File` arguments are
easy to swap, and that would write over the wrong one. The old `File` still reads what it had.

## How the file is replaced

`FileWriter.save` already does most of this for the save panel. It writes the new file whole into the folder that macOS
gives for this on the same volume, flushes it and renames it.

| Case | What happens | Today |
|---|---|---|
| The disk is full, or the app or the Mac stops in the middle | Whoever reads finds the old file or the new one, whole | there |
| A link | It stays, and the file that it names is replaced | there |
| Moved or renamed since it was opened | The open descriptor gives the new path | there, for reading |
| Changed by another app | `Changed`, and nothing is written. The place is compared with what was opened, by file number, size and time, just before the rename | the comparison is there |
| A read-only file | `AccessDenied`. A rename doesn't look at the file's own permissions, so the host asks first | new |
| Tags and permissions | The new file gets the extended attributes, permissions, access list and creation date of the old one, and none from the contents | new: a save keeps only the basic permissions |
| App Sandbox, which gives the file and not its folder | The rename goes straight to the path. Without access it is `AccessDenied`, and the app offers Save As | there, and not yet run in a sandbox |

"Let an app opt in to the App Sandbox" tries the last case by hand: a save over an old file, and a file that was renamed since it was opened.

The wire number is 201, which `docs/wire-numbers.adoc` keeps for this under the name `replace_file`. The answers are those of `save_file`,
with a reason each for `Changed` and `NotSaved`, so the tags 27 and 28 become free.

## Two saves of one file

The queue for saves has one place, and gives it away when a disk stalls. So without more, an older save could land after a
newer one, and both would answer `Ok`. A second save that still names the old `File` would also find the app's own first save, and answer `Changed`.

So a `File` that a person opened has a small record, which each `File` that `save_back` answers with shares:

- what the place had when it was opened or when the app last saved it. That is what is compared.
- a `StoreOrder`, used as it is for stored files. One save at a time compares and renames. A newer save that
  succeeded ends the older ones, which answer `Ok` with the newer file.

A quit waits for these saves as for the others, through `InFlight`.

## Limits

- Another app can write in the moment between the comparison and the rename, and that change is lost.
- A hard link to the old file keeps the old content.
- Other apps and iCloud Drive aren't told beforehand (`NSFileCoordinator`), as for `save_file`. Add that for both when it causes a fault.

## Modelling

None. `stored_files` models `StoreOrder`, and `quit_saves` the saves that a quit waits for. If `StoreOrder` has to change for this, its model changes with it.

## Tests

- **Host:** two saves of which the first stalls, a second save with the old `File`, a change and a replacement by another app with `Refuse` and with `Overwrite`,
  a read-only file, a full disk, a link, a file that was moved, a folder without access, and the tags, permissions, access list and creation date of the result.
  A slice, an asset, a stored file and a job's file answer `NotSaved`.
- **Spec:** one in `tests/apps/files` opens a file, saves twice, lets another app change it, and answers `Changed`. It needs a step in which another app
  changes a file of the spec.
- **The example:** its specs cover Save, and what the person chooses after `Changed`.

## Documentation

- `docs/files.adoc`: a section on saving back, with the example's code and what to offer after `Changed`.
- `docs/services.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc` and `docs/search-config.tsv`: the function, the step, the number and the names.
- `docs/architecture-services.adoc`, "Files": the record and the order of saves.

## Performance

- **What can grow:** the size of the contents, and the number of saves one after another.
- **Record:** the spec of `tests/apps/files`, and the example's.
- **Expected cost:** one request and one answer for a save, the same at every size. The comparison reads no bytes. Two saves
  leave as many live handles as one, once the app has let go of the old `File`.
- **Look for:** the old `File` kept, so that each save adds one, and a document that is encoded at each key press to see whether it changed.
- **Queries:** `turns`, `allocations`, `effects` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A person of the example saves to the file that they opened, without a panel.
- [ ] Each case of the table has a test, and the sandbox was tried by hand.
- [ ] Its captures show that it is efficient, as "Performance" asks.
