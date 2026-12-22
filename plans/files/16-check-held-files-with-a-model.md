---
title: Check held files, their readers and their descriptors with a model
area: files
kind: chore
size: M
depends_on: []
needs_roc_signals_release: no
touches: [models/held_files.qnt, models/captures/, models/parsed/, host/effects/FileJobs.swift, host/effects/FileService.swift, host/effects/Files.swift, host/observe/, host/tests/, docs/conventions.adoc, docs/architecture-services.adoc]
---

A file that the app holds has one open descriptor, which the page, requests, workers and the audio player share. `models/handle_table.qnt` covers the slot of a handle. Host tests cover the rest with chosen examples: which version a read answers, when the descriptor closes, how many files a drop refuses, and what a job on a dead volume keeps. This plan checks those rules over generated histories, and against captures of real runs.

## Modelling

Quint. A new model, `models/held_files.qnt`, instead of more state in `handle_table.qnt`, because a table knows nothing of files.

- State: files with an identity and a version. Entries, each with the version it was opened at and the set of its owners. Jobs, each waiting, running, stalled or cancelled, and the places and spares of `FileJobs`.
- Actions: `deliver(offered)`, `startRead`, `begin`, `readFound(job, found)`, `finish`, `cancel`, `look`, `release`, `sendToWorker`, and what other programs do: `envRename`, `envReplace`, `envEdit` and `envStop`, after which a call on that volume does not return.
- Invariants:
  - `invReadIsOneVersion`: an answer is of the version that was opened, or `Unreadable`;
  - `invDescriptorOwned`: a descriptor is open exactly while something owns it;
  - `invRefusedCounted`: the files minted and the files refused add up to those offered;
  - `invStuckBounded`: no more jobs run than there are places and spares, and jobs that move never exceed the places;
  - `invOrderKept`: waiting jobs start in the order they were given, and a withdrawn one takes no place;
  - `invCallerAnsweredOnce`: a caller gets one answer, and a cancel gives it at once.
- Witness runs: a file edited between two chunks, a handle released during its read, a drop past the limit, every place stuck and one freed, and a cancel before, during and after the work.
- `host/tests/HeldFilesModelTests.swift` replays the histories against `FileJobs`, `FileEntry` and the file service in a temporary directory, with a timer that the test fires and gates that stand for a dead volume.

Capture validation: the main thread records `deliver`, `startRead`, `cancel` and `release`. The job records `begin` and `readFound` on its own thread. The names of the findings are `Whole`, `Changed` and `Gone`. Captures come from `tests/apps/files` and Checksum.

roc-star: none, because no Roc code changes.

## Tests

- The replay, the witness runs, and capture validation, plain and with the thread sanitizer.
- Three mutants of the host fail it: a descriptor closed at the first release, a version checked only before the read, and a withdrawn job that keeps its place in the order.

## Documentation

- `docs/conventions.adoc` ("The models", reference): the new model.
- `docs/architecture-services.adoc` ("Files", explanation): links to it.

## Performance

- **What can grow:** nothing in the app. A recorded run gains a fixed number of transitions for each request.
- **Record:** `many-files` of Checksum, before and after.
- **Expected cost:** the same turns and allocations. The recorder's own bytes for each request stay in proportion to the requests.
- **Look for:** a transition for each chunk of a read.
- **Queries:** `compare` and `health`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `models/held_files.qnt` has the six invariants and the witness runs, and its replay passes on the real host.
- [ ] Captures of `tests/apps/files` and Checksum pass validation, and each of the three mutants fails.
- [ ] The time of the `models` stage is reported before and after.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
